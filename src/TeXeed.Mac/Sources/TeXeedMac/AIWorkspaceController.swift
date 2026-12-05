import AppKit

@MainActor final class AIWorkspaceController {
    private let view: AIWorkspaceView
    private weak var window: NSWindow?
    private var root: String?
    private var notebook: AINotebook?
    private var selectedID: String?
    private var draftTask: Task<Void, Never>?
    private var practiceDelay: Task<Void, Never>?
    private var practiceWrites: Task<AINotebook?, Error>?
    private var practiceWriteGeneration = 0
    private var pendingPractice: [PracticeKey: AIPracticeEdit] = [:]

    private struct PracticeKey: Hashable {
        let root: String
        let conversation: String
        let turn: String
        let segment: String
        let kind: String
        let field: String
    }
    private var composerWrite: Task<AINotebook, Error>?
    private var sendTask: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?
    private var draftEdit: DraftEdit?
    private var cleanupTasks: [Task<Void, Never>] = []
    private let itemsPopover = NSPopover()
    private let entriesController = AIEntriesController()
    private var entriesKind: String?
    private let annotationPopover = NSPopover()
    private var annotationEditor: AIAnnotationEditor?
    private var annotationTask: Task<Void, Never>?
    private var annotationWrite: Task<AINotebook, Error>?
    private var pendingAnnotation: AnnotationDraft?
    private var revisionTask: Task<Void, Never>?
    private var revisionPanel: AIRevisionPanel?
    private var revisionDraftDelay: Task<Void, Never>?
    private var revisionWrites: Task<Void, Never>?
    private var pendingRevisionEdits: [String: AIRevisionChange] = [:]
    var onExternalReference: ((AIReference) -> Void)?
    var onProjectTool: ((AIProjectToolRequest) async throws -> AIProjectToolReply)?

    private struct AnnotationDraft: Equatable {
        let root: String
        let conversation: String
        let id: String
        let text: String
        let images: [AIPastedQuoteImage]
    }

    var hasCleanup: Bool { !cleanupTasks.isEmpty }

    private struct DraftEdit: Equatable {
        let root: String
        let conversation: String
        let text: String
    }

    init(view: AIWorkspaceView, window: NSWindow) {
        self.view = view
        self.window = window
        view.onSelect = { [weak self] in self?.select($0) }
        view.onNew = { [weak self] in self?.newConversation() }
        view.onDraft = { [weak self] in self?.draftChanged($0) }
        view.onSend = { [weak self] in self?.send($0) }
        view.onRetry = { [weak self] id in
            guard let self, let last = conversation?.turns.last, last.id == id, last.canRetry == true else { return }
            send(last.prompt ?? last.question, retryID: id)
        }
        view.onStop = { [weak self] in self?.sendTask?.cancel() }
        view.onPracticeEdit = { [weak self] turn, edit in self?.stagePractice(turn: turn, edit: edit) }
        view.onPracticeAttachment = { [weak self] turn, edit, kind in self?.attachPractice(turn: turn, edit: edit, kind: kind) }
        view.onPracticeAction = { [weak self] turn, action in self?.performPractice(turn: turn, action: action) }
        view.onSettings = { [weak self] in self?.settings() }
        view.onModel = { [weak self] in self?.chooseModel() }
        view.onPermissions = { [weak self] in self?.changePermissions() }
        view.onRelationships = { [weak self] in self?.showRelationships() }
        view.onAddAttachment = { [weak self] in self?.chooseAttachments($0) }
        view.onPasteAttachments = { [weak self] in self?.addAttachments($0) }
        view.onMention = { [weak self] input, before, after in self?.attachMention(input, before: before, after: after) }
        view.onAttachments = { [weak self] in self?.showEntries("attachment", anchor: $0) }
        view.onReferences = { [weak self] in self?.showEntries("reference", anchor: $0) }
        view.onAnswerAnnotation = { [weak self] selection, position in
            guard let self, let root else { return }
            createAnnotation(.init(kind: "answer", answer: selection), root: root, anchor: view, position: position)
        }
        view.onFollowUp = { [weak self] in self?.branch($0) }
        view.onBranchOrigin = { [weak self] in self?.openBranchOrigin() }
        view.onOpenReference = { [weak self] in self?.openReference($0) }
        view.onEditAnswer = { [weak self] in self?.editRevision($0, paragraph: $1) }
        view.onAIRevise = { [weak self] in self?.askRevisionInstruction($0) }
        view.onRevisionHistory = { [weak self] in self?.showRevisionHistory($0) }
        itemsPopover.behavior = .transient
        itemsPopover.contentViewController = entriesController
        itemsPopover.contentSize = NSSize(width: 410, height: 285)
        annotationPopover.behavior = .applicationDefined
    }

    func show(root newRoot: String) {
        if root == newRoot { return }
        retireActiveWork()
        root = newRoot
        view.setMentionRoot(newRoot)
        selectedID = nil
        notebook = nil
        view.show(nil)
        view.setActivity("正在读取会话…", sending: false)
        loadTask = Task { [weak self] in await self?.load(root: newRoot) }
    }

    func settings() {
        guard let window else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                let state: AIProfiles = try await Bridge.required(BridgeRequest("aiProfiles"))
                let dialog = AIProfileDialog(state: state)
                dialog.begin(for: window) { [weak self] profile, token, account, active in
                    self?.saveProfile(profile, token: token, account: account, active: active)
                }
            } catch { alert(error) }
        }
    }

    func close() {
        guard root != nil else { return }
        retireActiveWork()
        root = nil
        view.setMentionRoot(nil)
        selectedID = nil
        notebook = nil
        view.show(nil)
    }

    func finishCleanup() async {
        let tasks = cleanupTasks
        cleanupTasks.removeAll()
        for task in tasks { await task.value }
    }

    private func retireActiveWork() {
        loadTask?.cancel()
        draftTask?.cancel()
        practiceDelay?.cancel()
        if let write = schedulePracticeWrite() {
            let save = Task { [weak self] in
                do { _ = try await write.value }
                catch { self?.view.showNotice(error.localizedDescription) }
            }
            cleanupTasks.append(save)
        }
        annotationTask?.cancel()
        revisionTask?.cancel()
        if let panel = revisionPanel, let root, let id = selectedID {
            revisionDraftDelay?.cancel()
            let pending = drainRevisionEdits(adding: panel.activeChange)
            let previous = revisionWrites
            let save = Task { [weak self] in
                await previous?.value
                do { _ = try await self?.revisionRequest("aiRevisionDraft", root: root, id: id, revision: panel.revision, changes: pending) }
                catch { self?.view.showNotice(error.localizedDescription) }
            }
            if !pending.isEmpty { cleanupTasks.append(save) }
        }
        revisionPanel = nil
        view.setRevisionPanel(nil)
        annotationPopover.close()
        itemsPopover.close()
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
            let write = writeComposer(Self.draftRequest(draft))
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

    private func load(root: String) async {
        do {
            var request = BridgeRequest("aiNotebook")
            request.root = root
            let value: AINotebook = try await Bridge.required(request)
            guard self.root == root, !Task.isCancelled else { return }
            apply(value, selection: selectedID, replaceDraft: draftEdit == nil)
            view.setActivity("", sending: false)
        } catch is CancellationError {
            return
        } catch {
            if self.root == root { view.setActivity(error.localizedDescription, sending: false) }
        }
    }

    private func apply(_ value: AINotebook, selection: String? = nil, replaceDraft: Bool = true) {
        notebook = value
        selectedID = selection ?? value.activeConversationId
        view.show(value, selectedID: selectedID, replaceDraft: replaceDraft)
        refreshEntries()
    }

    private func draftChanged(_ text: String) {
        guard let root, let selectedID else { return }
        let draft = DraftEdit(root: root, conversation: selectedID, text: text)
        draftEdit = draft
        draftTask?.cancel()
        draftTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(for: .milliseconds(300))
                let latest = try await writeComposer(Self.draftRequest(draft)).value
                guard draftEdit == draft, self.root == draft.root, selectedID == draft.conversation else { return }
                acceptDraftSave(latest, for: draft)
            } catch is CancellationError {
                return
            } catch {
                view.setActivity("草稿保存失败 · " + error.localizedDescription, sending: false)
            }
        }
    }

    private static func draftRequest(_ draft: DraftEdit) -> BridgeRequest {
        var request = BridgeRequest("aiDraft")
        request.root = draft.root
        request.conversationId = draft.conversation
        request.text = draft.text
        return request
    }

    private func writeComposer(_ request: BridgeRequest) -> Task<AINotebook, Error> {
        let previous = composerWrite
        let writing = Task<AINotebook, Error> {
            _ = await previous?.result
            return try await Bridge.required(request)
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

    private func flushDraft() async throws {
        try await flushPractice()
        draftTask?.cancel()
        if let pending = draftEdit {
            let latest = try await writeComposer(Self.draftRequest(pending)).value
            if draftEdit == pending { acceptDraftSave(latest, for: pending) }
        } else { _ = await composerWrite?.result }
    }

    private var conversation: AIConversation? { notebook?.conversations.first { $0.id == selectedID } }

    private func stagePractice(turn: String, edit: AIPracticeEdit) {
        guard let root, let selectedID, sendTask == nil else { return }
        let key = PracticeKey(root: root, conversation: selectedID, turn: turn, segment: edit.segmentId,
                              kind: edit.type, field: edit.id)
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

    private func flushPractice() async throws {
        practiceDelay?.cancel()
        let expectedRoot = root
        let expectedConversation = selectedID
        let write = schedulePracticeWrite()
        let generation = practiceWriteGeneration
        defer { if generation == practiceWriteGeneration { practiceWrites = nil } }
        let result = try await write?.value
        guard let result, let expectedConversation, generation == practiceWriteGeneration,
              root == expectedRoot, selectedID == expectedConversation, pendingPractice.isEmpty,
              result.conversations.contains(where: { $0.id == expectedConversation }) else { return }
        apply(result, selection: expectedConversation, replaceDraft: false)
    }

    private func attachPractice(turn: String, edit: AIPracticeEdit, kind: String) {
        guard let root, let id = selectedID, let window, sendTask == nil else { return }
        let panel = NSOpenPanel()
        panel.title = kind == "upload" ? "上传练习附件" : kind == "directory" ? "引用练习文件夹" : "引用练习文件"
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = kind != "directory"
        panel.canChooseDirectories = kind == "directory"
        panel.directoryURL = URL(fileURLWithPath: root, isDirectory: true)
        panel.beginSheetModal(for: window) { [weak self] answer in
            guard answer == .OK else { return }
            Task { [weak self] in
                guard let self, self.root == root, selectedID == id else { return }
                do {
                    try await flushPractice()
                    var request = BridgeRequest("aiAttachmentAdd")
                    request.root = root
                    request.conversationId = id
                    request.turnId = turn
                    request.formEdit = edit
                    request.attachments = panel.urls.map { .init(kind: kind == "upload" ? "upload" : "reference", path: $0.path) }
                    let value: AINotebook = try await Bridge.required(request)
                    if self.root == root, selectedID == id { apply(value, selection: id, replaceDraft: false) }
                } catch { alert(error) }
            }
        }
    }

    private func performPractice(turn: String, action: AIPracticePanel.Action) {
        guard let root, let id = selectedID, sendTask == nil else { return }
        let command: String
        switch action {
        case .confirm: command = "aiFormConfirm"
        case .retry: command = "aiFormRetry"
        case .cancel: command = "aiFormCancel"
        case .unlock: command = "aiFormUnlock"
        }
        let continuation = action == .confirm || action == .retry
        sendTask = Task { [weak self] in
            guard let self else { return }
            defer { if self.root == root { sendTask = nil } }
            do {
                try await flushPractice()
                var request = BridgeRequest(command)
                request.root = root
                request.conversationId = id
                request.turnId = turn
                let value: AINotebook
                if continuation {
                    let profiles: AIProfiles = try await Bridge.required(BridgeRequest("aiProfiles"))
                    guard let profile = profiles.active else { throw BridgeError(message: "请先在 AI 设置中启用一个连接。") }
                    request.profileId = profile.id
                    request.bearer = try await AIOAuth.bearer(for: profile)
                    let mailbox = try projectMailbox(for: root)
                    defer { mailbox?.finish() }
                    request.projectToolMailbox = mailbox?.directoryPath
                    view.setActivity("正在继续本轮…", sending: true, retrying: turn, continuingPractice: true)
                    value = try await Bridge.streaming(request) { [weak self] update in
                        guard let self, self.root == root, !relayProjectTool(update, via: mailbox) else { return }
                        if update.event != "accepted" { view.receive(update) }
                    }
                } else {
                    value = try await Bridge.required(request)
                }
                guard self.root == root, selectedID == id else { return }
                apply(value, selection: id, replaceDraft: false)
                view.setActivity("", sending: false)
            } catch is CancellationError {
                if self.root == root { await load(root: root) }
            } catch {
                if self.root == root { view.setActivity(error.localizedDescription, sending: false) }
            }
        }
    }

    private func projectMailbox(for root: String) throws -> AIProjectToolMailbox? {
        onProjectTool == nil ? nil : try AIProjectToolMailbox(root: root)
    }

    private func relayProjectTool(_ event: BridgeProgress, via mailbox: AIProjectToolMailbox?) -> Bool {
        mailbox?.accept(event) { [weak self] request in
            guard let self, let handler = onProjectTool else { throw BridgeError(message: "项目已关闭。") }
            return try await handler(request)
        } ?? false
    }

    private func select(_ id: String, revealing anchor: AIAnswerAnchor? = nil, owner: String? = nil) {
        guard sendTask == nil else { return }
        if id == selectedID {
            if let anchor { view.reveal(anchor, owner: owner) }
            return
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                try await flushDraft()
                try await flushAnnotation()
                try await closeRevisionPanel()
                annotationPopover.close()
                guard let root else { return }
                var request = BridgeRequest("aiNotebook")
                request.root = root
                request.conversationId = id
                let value: AINotebook = try await Bridge.required(request)
                guard self.root == root else { return }
                apply(value, selection: id)
                if let anchor { view.reveal(anchor, owner: owner) }
            } catch { alert(error) }
        }
    }

    private func newConversation() {
        guard sendTask == nil, let root else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                try await flushDraft()
                try await closeRevisionPanel()
                var request = BridgeRequest("aiNew")
                request.root = root
                let value: AINotebook = try await Bridge.required(request)
                if self.root == root { apply(value) }
            } catch { alert(error) }
        }
    }

    private func send(_ text: String, retryID: String? = nil) {
        guard sendTask == nil, let root, let conversation = selectedID else { return }
        view.setActivity("正在连接…", sending: true, pending: text, retrying: retryID)
        sendTask = Task { [weak self] in
            guard let self else { return }
            defer { if self.root == root { sendTask = nil } }
            do {
                try await flushDraft()
                try await flushAnnotation()
                let profiles: AIProfiles = try await Bridge.required(BridgeRequest("aiProfiles"))
                guard let profile = profiles.active else {
                    view.setActivity("请先在 AI 设置中启用一个连接", sending: false)
                    settings()
                    return
                }
                let clarification = retryID == nil ? self.conversation?.pendingRevision : nil
                if let clarification {
                    try await performAIRevision(root: root, conversation: conversation, turn: clarification.turnId,
                                                instruction: text, profile: profile, taskId: clarification.taskId, submittedDraft: text)
                    return
                }
                let revisionTarget = retryID == nil ? try await detectRevision(root: root, conversation: conversation, text: text) : nil
                if let target = revisionTarget?.turnId, self.conversation?.permission != .readOnly {
                    let referenceText = self.conversation?.references.filter { $0.selected && $0.answerAnchor?.turnId == target }
                        .map(\.text).filter { !$0.isEmpty }.joined(separator: "\n") ?? ""
                    let instructions = [text, referenceText].filter { !$0.isEmpty }.joined(separator: "\n")
                    try await performAIRevision(root: root, conversation: conversation, turn: target, instruction: instructions, profile: profile, submittedDraft: text)
                    return
                }
                if let notice = revisionTarget?.notice { view.showNotice(notice) }
                var request = BridgeRequest("aiSend")
                request.root = root
                request.conversationId = conversation
                request.text = retryID == nil ? text : nil
                request.turnId = retryID
                request.profileId = profile.id
                request.bearer = try await AIOAuth.bearer(for: profile)
                let mailbox = try projectMailbox(for: root)
                defer { mailbox?.finish() }
                request.projectToolMailbox = mailbox?.directoryPath
                view.setActivity("正在等待答复…", sending: true, pending: text, retrying: retryID)
                let value: AINotebook = try await Bridge.streaming(request) { [weak self] event in
                    guard let self, self.root == root else { return }
                    if relayProjectTool(event, via: mailbox) { return }
                    if event.event == "accepted" {
                        if retryID == nil, view.clearDraft(ifMatching: text) {
                            draftTask?.cancel()
                            draftEdit = nil
                        }
                    } else { view.receive(event) }
                }
                guard self.root == root else { return }
                apply(value, selection: conversation, replaceDraft: false)
                let last = value.conversations.first(where: { $0.id == conversation })?.turns.last
                view.setActivity(last?.error ?? "", sending: false)
            } catch is CancellationError {
                if self.root == root {
                    // Reload after the signalled bridge has persisted the interrupted turn.
                    Task { [weak self] in await self?.load(root: root) }
                }
            } catch {
                if self.root == root { view.setActivity(error.localizedDescription, sending: false) }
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
                request.conversationId = id
                request.answerSelection = selection
                let result: AINotebook = try await Bridge.required(request)
                guard self.root == root, selectedID == id else { return }
                annotationPopover.close()
                apply(result)
                view.focusComposer()
            } catch { alert(error) }
        }
    }

    private func openBranchOrigin() {
        guard let conversation, let parent = conversation.parentConversationId,
              let anchor = conversation.branchAnchor else { return }
        select(parent, revealing: anchor, owner: conversation.id)
    }

    private func openReference(_ reference: AIReference) {
        guard let anchor = reference.answerAnchor, let source = reference.sourceConversationId else {
            onExternalReference?(reference)
            return
        }
        select(source, revealing: anchor, owner: reference.protected ? selectedID : reference.ownerId)
    }

    private func chooseAttachments(_ kind: String) {
        guard let root, let window else { return }
        let panel = NSOpenPanel()
        panel.title = kind == "upload" ? "上传文件" : kind == "directory" ? "引用文件夹" : "引用文件"
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = kind != "directory"
        panel.canChooseDirectories = kind == "directory"
        panel.directoryURL = URL(fileURLWithPath: root, isDirectory: true)
        panel.beginSheetModal(for: window) { [weak self] answer in
            guard answer == .OK else { return }
            self?.addAttachments(panel.urls.map { .init(kind: kind == "upload" ? "upload" : "reference", path: $0.path) })
        }
    }

    func addAttachments(_ inputs: [AIAttachmentInput]) {
        guard !inputs.isEmpty else { return }
        changeEntries("aiAttachmentAdd") { $0.attachments = inputs }
    }

    private func attachMention(_ input: AIAttachmentInput, before: String, after: String) {
        guard let root, let id = selectedID else { return }
        draftTask?.cancel()
        draftEdit = nil
        var request = BridgeRequest("aiAttachmentAdd")
        request.root = root
        request.conversationId = id
        request.text = after
        request.attachments = [input]
        let write = writeComposer(request)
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
        entriesKind = kind
        refreshEntries()
        if itemsPopover.isShown { itemsPopover.close() }
        itemsPopover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    }

    private func refreshEntries() {
        guard let entriesKind, let conversation else { return }
        if entriesKind == "attachment" {
            entriesController.display(title: "附件", entries: conversation.attachments.map { item in
                AIEntriesController.Entry(name: item.name, detail: item.isFolder ? "" : item.typeLabel, selected: item.selected,
                                          toggle: { [weak self] checked in
                    self?.changeEntries("aiAttachmentSelect") { $0.attachmentId = item.id; $0.attachmentSelected = checked }
                }, actions: [.init(name: "移除") { [weak self] in
                    self?.changeEntries("aiAttachmentRemove") { $0.attachmentId = item.id }
                }])
            }, empty: "从加号上传文件、引用项目路径，也可以粘贴文件或图片。")
        } else {
            entriesController.display(title: "引用", entries: conversation.references.map { reference in
                let toggle: ((Bool) -> Void)? = reference.selectionLocked ? nil : { [weak self] checked in
                    self?.changeEntries("aiAnnotationUpdate") { $0.referenceId = reference.id; $0.referenceSelected = checked }
                }
                var actions: [AIEntriesController.Action] = [.init(name: "回到出处") { [weak self] in
                    self?.itemsPopover.close()
                    self?.openReference(reference)
                }]
                if !reference.protected {
                    actions.append(.init(name: "编辑批注") { [weak self] in
                        guard let self else { return }
                        itemsPopover.close()
                        editAnnotation(reference, anchor: view, position: NSRect(x: 16, y: 80, width: 180, height: 32))
                    })
                }
                let details = [reference.summary, reference.text].filter { !$0.isEmpty }.joined(separator: "\n")
                return .init(name: reference.title, detail: details, selected: reference.selected, toggle: toggle, actions: actions)
            }, empty: "从源码、PDF 或 AI 回答中选择需要引用的区域。")
        }
    }

    private func changeEntries(_ command: String, configure: @escaping (inout BridgeRequest) -> Void) {
        guard let root, let id = selectedID else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                var request = BridgeRequest(command)
                request.root = root
                request.conversationId = id
                configure(&request)
                let result: AINotebook = try await Bridge.required(request)
                guard self.root == root, selectedID == id else { return }
                apply(result, selection: id, replaceDraft: false)
            } catch { alert(error) }
        }
    }

    func createAnnotation(_ input: AIAnnotationInput, root projectRoot: String, anchor: NSView, position: NSRect) {
        show(root: projectRoot)
        Task { [weak self, weak anchor] in
            guard let self, let anchor else { return }
            do {
                await loadTask?.value
                guard root == projectRoot, let id = selectedID else { return }
                try await flushAnnotation()
                var request = BridgeRequest("aiAnnotationAdd")
                request.root = projectRoot
                request.conversationId = id
                request.annotation = input
                let prior = Set(conversation?.references.map { $0.id } ?? [])
                let result: AINotebook = try await Bridge.required(request)
                guard root == projectRoot, selectedID == id else { return }
                apply(result, selection: id, replaceDraft: false)
                if let added = conversation?.references.last(where: { !prior.contains($0.id) }) {
                    editAnnotation(added, anchor: anchor, position: position)
                }
            } catch { alert(error) }
        }
    }

    private func editAnnotation(_ reference: AIReference, anchor: NSView, position: NSRect) {
        guard let root, let id = selectedID else { return }
        Task { [weak self, weak anchor] in
            guard let self, let anchor else { return }
            do {
                try await flushAnnotation()
                var request = BridgeRequest("aiAnnotationDetail")
                request.root = root
                request.conversationId = id
                request.referenceId = reference.id
                let detail: AIAnnotationDetail = try await Bridge.required(request)
                guard self.root == root, selectedID == id, anchor.window != nil else { return }
                let editor = AIAnnotationEditor(detail: detail)
                editor.onDraft = { [weak self] text, images in
                    self?.stageAnnotation(.init(root: root, conversation: id, id: reference.id, text: text, images: images))
                }
                editor.onDone = { [weak self] text, images in
                    self?.finishAnnotation(.init(root: root, conversation: id, id: reference.id, text: text, images: images))
                }
                editor.onRemove = { [weak self] in
                    self?.annotationTask?.cancel()
                    self?.pendingAnnotation = nil
                    self?.annotationPopover.close()
                    self?.removeAnnotation(reference.id)
                }
                annotationPopover.close()
                annotationEditor = editor
                annotationPopover.contentViewController = editor
                annotationPopover.contentSize = editor.view.frame.size
                annotationPopover.show(relativeTo: position, of: anchor, preferredEdge: .maxY)
                if let source = detail.reference.answerAnchor, source.previewKind == "formula" {
                    view.previewFormula(source) { [weak editor] image in
                        if let image { editor?.displayFormula(image) }
                    }
                }
            } catch { alert(error) }
        }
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
                annotationPopover.close()
                annotationEditor = nil
            } catch { alert(error) }
        }
    }

    private func flushAnnotation() async throws {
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
        request.root = draft.root
        request.conversationId = draft.conversation
        request.referenceId = draft.id
        request.text = draft.text
        request.referenceSelected = selected
        request.annotation = .init(kind: "update", images: draft.images)
        return try await Bridge.required(request)
    }

    private func changePermissions() {
        guard let conversation, let window else { return }
        let selection = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 255, height: 28))
        selection.addItems(withTitles: AIConversationPermission.allCases.map { $0.label })
        selection.selectItem(at: AIConversationPermission.allCases.firstIndex(of: conversation.permission) ?? 2)
        let alert = NSAlert()
        alert.messageText = "会话权限"
        alert.informativeText = "这项设置决定 AI 何时可以写回本会话的回答。"
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        alert.accessoryView = selection
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self, selectedID == conversation.id else { return }
            let value = AIConversationPermission.allCases[selection.indexOfSelectedItem]
            changeEntries("aiPermission") { $0.permission = value }
        }
    }

    private func showRelationships() {
        guard let notebook, let current = conversation, let window else { return }
        let graph = AIConversationGraph(notebook: notebook, current: current.id)
        graph.begin(for: window) { [weak self] in self?.select($0) }
    }


    var isEditingAnswer: Bool { revisionPanel != nil }

    func commitAnswerIfEditing() {
        guard revisionPanel != nil else { return }
        commitRevision()
    }

    private func detectRevision(root: String, conversation: String, text: String) async throws -> AIRevisionTarget {
        var request = BridgeRequest("aiRevisionTarget")
        request.root = root
        request.conversationId = conversation
        request.text = text
        return try await Bridge.required(request)
    }

    private func getRevision(root: String, id: String, turn: String) async throws -> AIRevision {
        var request = BridgeRequest("aiRevision")
        request.root = root
        request.conversationId = id
        request.turnId = turn
        return try await Bridge.required(request)
    }

    private func editRevision(_ turn: String, paragraph: String?) {
        guard let root, let id = selectedID, sendTask == nil else { return }
        revisionTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await closeRevisionPanel()
                let revision = try await getRevision(root: root, id: id, turn: turn)
                guard self.root == root, selectedID == id else { return }
                let panel = AIRevisionPanel(revision, paragraph: paragraph)
                panel.onDraft = { [weak self] in self?.queueRevisionEdit($0) }
                panel.onChangeStructure = { [weak self] changes, target in self?.writeRevisionStructure(changes, focus: target) }
                panel.onMerge = { [weak self] row in self?.joinRevisionParagraph(row) }
                panel.onCommit = { [weak self] in self?.commitRevision() }
                panel.onReturn = { [weak self] in
                    Task {
                        do { try await self?.closeRevisionPanel() }
                        catch { self?.alert(error) }
                    }
                }
                panel.onHistory = { [weak self] in self?.showRevisionHistory(turn) }
                revisionPanel = panel
                view.setRevisionPanel(panel)
            } catch { alert(error) }
        }
    }

    private func queueRevisionEdit(_ edit: AIRevisionChange) {
        pendingRevisionEdits[edit.row] = edit
        revisionDraftDelay?.cancel()
        revisionDraftDelay = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(330)) }
            catch { return }
            self?.scheduleRevisionDraft()
        }
    }

    private func drainRevisionEdits(adding edit: AIRevisionChange? = nil) -> [AIRevisionChange] {
        if let edit { pendingRevisionEdits[edit.row] = edit }
        let changes = Array(pendingRevisionEdits.values)
        pendingRevisionEdits.removeAll()
        return changes
    }

    private func scheduleRevisionDraft() {
        guard let panel = revisionPanel, let root, let id = selectedID else { return }
        let changes = drainRevisionEdits()
        guard !changes.isEmpty else { return }
        let last = revisionWrites
        let revision = panel.revision
        revisionWrites = Task { [weak self, weak panel] in
            await last?.value
            guard let self, let panel else { return }
            do {
                let value = try await revisionRequest("aiRevisionDraft", root: root, id: id, revision: revision, changes: changes)
                if revisionPanel === panel { panel.display(value, keepEditing: true) }
            } catch {
                if revisionPanel === panel {
                    for edit in changes where pendingRevisionEdits[edit.row] == nil { pendingRevisionEdits[edit.row] = edit }
                    panel.setBusy(false, note: error.localizedDescription)
                }
            }
        }
    }

    private func writeRevisionStructure(_ changes: [AIRevisionChange], focus: String?) {
        guard let panel = revisionPanel, let root, let id = selectedID else { return }
        revisionDraftDelay?.cancel()
        let touched = Set(changes.map { $0.row })
        let staged = drainRevisionEdits().filter { !touched.contains($0.row) }
        panel.setBusy(true, note: "正在保存段落…")
        let last = revisionWrites
        revisionWrites = Task { [weak self, weak panel] in
            await last?.value
            guard let self, let panel, revisionPanel === panel else { return }
            do {
                let value = try await revisionRequest("aiRevisionDraft", root: root, id: id, revision: panel.revision, changes: staged + changes)
                guard revisionPanel === panel else { return }
                panel.display(value, selecting: focus, focus: true)
                panel.setBusy(false)
            } catch { panel.setBusy(false, note: error.localizedDescription) }
        }
    }

    private func joinRevisionParagraph(_ row: String) {
        guard let panel = revisionPanel, let root, let id = selectedID else { return }
        revisionDraftDelay?.cancel()
        if let edit = panel.activeChange { pendingRevisionEdits[edit.row] = edit }
        scheduleRevisionDraft()
        let last = revisionWrites
        panel.setBusy(true)
        revisionWrites = Task { [weak self, weak panel] in
            await last?.value
            guard let self, let panel, revisionPanel === panel else { return }
            do {
                var request = BridgeRequest("aiRevisionJoin")
                request.root = root
                request.conversationId = id
                request.turnId = panel.revision.turnId
                request.revisionVersion = panel.revision.version
                request.revisionJoinRowId = row
                let value: AIRevision = try await Bridge.required(request)
                panel.display(value, selecting: row, focus: true)
                panel.setBusy(false)
            } catch { panel.setBusy(false, note: error.localizedDescription) }
        }
    }

    private func revisionRequest(_ command: String, root: String, id: String, revision: AIRevision,
                                 changes: [AIRevisionChange]? = nil, profile: AIProfile? = nil) async throws -> AIRevision {
        var request = BridgeRequest(command)
        request.root = root
        request.conversationId = id
        request.turnId = revision.turnId
        request.revisionVersion = revision.version
        request.revisionChanges = changes?.isEmpty == false ? changes : nil
        if let profile {
            request.profileId = profile.id
            request.bearer = try await AIOAuth.bearer(for: profile)
        }
        return try await Bridge.required(request)
    }

    private func closeRevisionPanel() async throws {
        guard let panel = revisionPanel, let root, let id = selectedID else { return }
        revisionDraftDelay?.cancel()
        await revisionWrites?.value
        let changes = drainRevisionEdits(adding: panel.activeChange)
        if !changes.isEmpty {
            _ = try await revisionRequest("aiRevisionDraft", root: root, id: id, revision: panel.revision, changes: changes)
        }
        revisionPanel = nil
        view.setRevisionPanel(nil)
    }

    private func commitRevision() {
        guard let root, let id = selectedID, let panel = revisionPanel else { return }
        revisionDraftDelay?.cancel()
        panel.setBusy(true, note: "正在校验与保存…")
        revisionTask = Task { [weak self, weak panel] in
            guard let self, let panel else { return }
            await revisionWrites?.value
            let staged = drainRevisionEdits(adding: panel.activeChange)
            do {
                let profiles: AIProfiles = try await Bridge.required(BridgeRequest("aiProfiles"))
                _ = try await revisionRequest("aiRevisionCommit", root: root, id: id, revision: panel.revision, changes: staged, profile: profiles.active)
                guard self.root == root, selectedID == id, revisionPanel === panel else { return }
                revisionPanel = nil
                view.setRevisionPanel(nil)
                await load(root: root)
                view.showNotice("已保存用户修订。")
            } catch { panel.setBusy(false, note: error.localizedDescription) }
        }
    }

    private func showRevisionHistory(_ turn: String) {
        guard let root, let id = selectedID, let window else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                let revision = try await getRevision(root: root, id: id, turn: turn)
                AIRevisionHistoryDialog(revision.history ?? []).begin(for: window)
            } catch { alert(error) }
        }
    }

    private func askRevisionInstruction(_ turn: String) {
        guard let root, let id = selectedID, let window, sendTask == nil else { return }
        let ask = NSAlert()
        ask.messageText = "请 AI 改这一轮"
        ask.informativeText = "写下要改的位置和要保留的内容。"
        ask.addButton(withTitle: "开始改稿")
        ask.addButton(withTitle: "取消")
        let instruction = NSTextField(frame: NSRect(x: 0, y: 0, width: 420, height: 28))
        ask.accessoryView = instruction
        ask.window.initialFirstResponder = instruction
        ask.beginSheetModal(for: window) { [weak self] answer in
            guard answer == .alertFirstButtonReturn, let self else { return }
            let message = instruction.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !message.isEmpty else { view.showNotice("请输入改稿指令。"); return }
            view.setActivity("正在准备改稿…", sending: true, pending: message)
            sendTask = Task { [weak self] in
                guard let self else { return }
                defer { sendTask = nil }
                do {
                    try await flushAnnotation()
                    try await closeRevisionPanel()
                    let profiles: AIProfiles = try await Bridge.required(BridgeRequest("aiProfiles"))
                    guard let profile = profiles.active else { throw BridgeError(message: "请先启用 AI 连接。") }
                    try await performAIRevision(root: root, conversation: id, turn: turn, instruction: message, profile: profile)
                } catch is CancellationError { view.setActivity("已停止。", sending: false) }
                catch { view.setActivity(error.localizedDescription, sending: false) }
            }
        }
    }

    private func performAIRevision(root: String, conversation id: String, turn: String, instruction: String,
                                   profile: AIProfile, taskId: String? = nil, submittedDraft: String? = nil) async throws {
        try await closeRevisionPanel()
        var target = try await getRevision(root: root, id: id, turn: turn)
        guard target.canModelRevise else { throw BridgeError(message: "当前会话为只读，切换权限后才能让 AI 写回回答。") }
        if target.userDraft != nil {
            target = try await revisionRequest("aiRevisionCommit", root: root, id: id, revision: target, profile: profile)
        }
        var preview = BridgeRequest("aiRevisionPropose")
        preview.root = root
        preview.conversationId = id
        preview.turnId = turn
        preview.text = instruction
        preview.profileId = profile.id
        preview.bearer = try await AIOAuth.bearer(for: profile)
        preview.revisionVersion = target.version
        preview.revisionTaskId = taskId
        view.setActivity("AI 正在整理指定轮次…", sending: true, pending: instruction)
        let proposal: AIRevisionProposal = try await Bridge.required(preview)
        if proposal.awaitingReply == true {
            if let submittedDraft { try await clearSubmittedRevisionDraft(root, id: id, instruction: submittedDraft) }
            await load(root: root)
            view.setActivity(proposal.question ?? "等待你确认。", sending: false)
            return
        }
        if proposal.changes.isEmpty {
            if proposal.revisionTaskId != nil {
                if let submittedDraft { try await clearSubmittedRevisionDraft(root, id: id, instruction: submittedDraft) }
                await load(root: root)
            }
            view.setActivity(proposal.notice ?? "AI 未提交需要写回的修改。", sending: false)
            return
        }
        if proposal.requiresApproval {
            guard await approveRevision(proposal.preview) else {
                view.setActivity("改稿预览已关闭，保留原回答。", sending: false)
                return
            }
        }
        var save = BridgeRequest("aiRevisionApply")
        save.root = root
        save.conversationId = id
        save.turnId = turn
        save.revisionVersion = proposal.version
        save.revisionChanges = proposal.changes
        save.revisionOperationId = proposal.operationId
        save.revisionApproved = proposal.requiresApproval
        let _: AIRevision = try await Bridge.required(save)
        if let submittedDraft { try await clearSubmittedRevisionDraft(root, id: id, instruction: submittedDraft) }
        await load(root: root)
        view.setActivity("AI 修订已写回原轮。", sending: false)
    }

    private func clearSubmittedRevisionDraft(_ root: String, id: String, instruction: String) async throws {
        guard self.root == root, selectedID == id,
              view.draft.trimmingCharacters(in: .whitespacesAndNewlines) == instruction.trimmingCharacters(in: .whitespacesAndNewlines)
              else { return }
        _ = try await writeComposer(Self.draftRequest(.init(root: root, conversation: id, text: ""))).value
        if view.clearDraft(ifMatching: instruction) {
            draftTask?.cancel()
            draftEdit = nil
        } else {
            try await flushDraft()
        }
    }

    private func approveRevision(_ preview: String) async -> Bool {
        guard let window else { return false }
        let review = NSAlert()
        review.messageText = "确认写回改稿"
        review.addButton(withTitle: "允许写回")
        review.addButton(withTitle: "取消")
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 535, height: 315))
        let text = NSTextView(frame: scroll.bounds)
        text.isEditable = false
        text.font = .systemFont(ofSize: 15)
        text.autoresizingMask = [.width]
        text.isVerticallyResizable = true
        text.textContainer?.widthTracksTextView = true
        text.string = preview
        scroll.hasVerticalScroller = true
        scroll.documentView = text
        review.accessoryView = scroll
        return await withCheckedContinuation { continuation in
            review.beginSheetModal(for: window) { answer in continuation.resume(returning: answer == .alertFirstButtonReturn) }
        }
    }

    private func chooseModel() {
        guard let root, let id = selectedID, let window, sendTask == nil,
              let conversation = notebook?.conversations.first(where: { $0.id == id }) else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                let profiles: AIProfiles = try await Bridge.required(BridgeRequest("aiProfiles"))
                guard let profile = profiles.active else { settings(); return }
                let sheet = AIModelDialog(profile: profile, conversation: conversation)
                sheet.begin(for: window) { [weak self] model, effort in
                    self?.saveModel(model, effort, root: root, conversation: id)
                }
            } catch { alert(error) }
        }
    }

    private func saveModel(_ model: String?, _ effort: String?, root: String, conversation: String) {
        Task { [weak self] in
            guard let self else { return }
            do {
                try await flushDraft()
                var request = BridgeRequest("aiPreference")
                request.root = root
                request.conversationId = conversation
                request.model = model
                request.reasoningEffort = effort
                let value: AINotebook = try await Bridge.required(request)
                guard self.root == root, selectedID == conversation else { return }
                apply(value, selection: conversation, replaceDraft: false)
            } catch { alert(error) }
        }
    }

    private func saveProfile(_ profile: AIProfile?, token: String, account: AIOAuthAccount?, active: Bool) {
        Task { [weak self] in
            guard let self else { return }
            do {
                if let profile {
                    if let account { try AIOAuth.store(account, for: profile) }
                    else if profile.kind != "chatgpt", !token.isEmpty { try AIKeychain.write(token, profile: profile) }
                    var configure = BridgeRequest("aiConfigure")
                    configure.aiProfile = profile
                    configure.activateProfile = active
                    let profiles: AIProfiles = try await Bridge.required(configure)
                    if !active, profiles.activeProfileId == profile.id {
                        let _: AIProfiles = try await Bridge.required(BridgeRequest("aiActivate"))
                    }
                } else if !active {
                    let _: AIProfiles = try await Bridge.required(BridgeRequest("aiActivate"))
                }
                view.setActivity("", sending: false)
            } catch { alert(error) }
        }
    }

    private func alert(_ error: Error) {
        guard let window else { return }
        NSAlert(error: error).beginSheetModal(for: window)
    }
}

@MainActor final class AIProfileDialog: NSObject {
    private let state: AIProfiles
    private let openAuthorization: (URL) -> Bool
    private let alert = NSAlert()
    private let selection = NSPopUpButton()
    private let kind = NSPopUpButton()
    private let name = NSTextField()
    private let address = NSTextField()
    private let model = NSTextField()
    private let effort = NSTextField()
    private let secret = NSSecureTextField()
    private let signInButton = NSButton()
    private let modelCheck = NSButton()
    private var oauthAccount: AIOAuthAccount?
    private var signInTask: Task<Void, Never>?
    private var signInGeneration = UUID()
    private let info = NSTextField(wrappingLabelWithString: "")
    private let activate = NSButton(checkboxWithTitle: "启用此连接", target: nil, action: nil)

    init(state: AIProfiles, openAuthorization: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        self.state = state
        self.openAuthorization = openAuthorization
        super.init()
        alert.messageText = "AI 设置"
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "停用全部")
        alert.accessoryView = form()
        selection.selectItem(at: state.profiles.firstIndex(where: { $0.id == state.activeProfileId }) ?? 0)
        loadSelection()
    }

    func begin(for window: NSWindow, complete: @escaping (AIProfile?, String, AIOAuthAccount?, Bool) -> Void) {
        alert.beginSheetModal(for: window) { [self] response in
            signInTask?.cancel()
            if response == .alertThirdButtonReturn { complete(nil, "", nil, false); return }
            guard response == .alertFirstButtonReturn else { return }
            let endpoint = selectedKind == "chatgpt" ? AIOAuth.endpoint : address.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let components = URLComponents(string: endpoint),
                  let scheme = components.scheme?.lowercased(), let host = components.host, !host.isEmpty,
                  components.user == nil, components.password == nil, components.query == nil, components.fragment == nil,
                  scheme == "https" || (scheme == "http" && ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host.lowercased()))
            else {
                NSAlert(error: BridgeError(message: "请输入 HTTPS 服务地址。HTTP 仅用于本机连接。")).beginSheetModal(for: window)
                return
            }
            let title = name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else {
                NSAlert(error: BridgeError(message: "请输入连接名称。")).beginSheetModal(for: window)
                return
            }
            if selectedKind == "chatgpt", oauthAccount == nil,
               !(represented?.kind == "chatgpt" && (try? represented.flatMap { try AIOAuth.account(for: $0) }) != nil) {
                NSAlert(error: BridgeError(message: "请先登录 ChatGPT，再保存此连接。")).beginSheetModal(for: window)
                return
            }
            let profile = AIProfile(id: represented?.id ?? UUID().uuidString, name: title, baseUrl: endpoint,
                                    model: model.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
                                    reasoningEffort: effort.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
                                    kind: selectedKind)
            complete(profile, secret.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
                     selectedKind == "chatgpt" ? oauthAccount : nil, activate.state == .on)
        }
    }

    private var represented: AIProfile? {
        let index = selection.indexOfSelectedItem
        return state.profiles.indices.contains(index) ? state.profiles[index] : nil
    }

    private let connectionKinds = ["responses", "magpie", "chatgpt"]
    private var selectedKind: String { connectionKinds[max(0, min(connectionKinds.count - 1, kind.indexOfSelectedItem))] }

    @objc private func loadSelection() {
        cancelSignIn()
        oauthAccount = nil
        let profile = represented
        kind.selectItem(at: profile.flatMap { connectionKinds.firstIndex(of: $0.kind) } ?? 0)
        name.stringValue = profile?.name ?? ""
        address.stringValue = profile?.baseUrl ?? ""
        model.stringValue = profile?.model ?? ""
        effort.stringValue = profile?.reasoningEffort ?? ""
        secret.stringValue = ""
        activate.state = profile == nil || profile?.id == state.activeProfileId ? .on : .off
        applyKind()
    }

    @objc private func changeKind() {
        cancelSignIn()
        oauthAccount = nil
        address.stringValue = represented?.kind == selectedKind ? represented?.baseUrl ?? "" : ""
        applyKind()
    }

    private func applyKind() {
        let web = selectedKind == "chatgpt"
        address.isEnabled = !web
        secret.isEnabled = !web
        signInButton.isHidden = !web
        modelCheck.isEnabled = represented?.kind == selectedKind
        if web { address.stringValue = AIOAuth.endpoint }
        if web, let profile = represented, profile.kind == "chatgpt", let stored = try? AIOAuth.account(for: profile) {
            info.stringValue = stored.email.isEmpty ? "已授权" : "已授权 · " + stored.email
        } else { info.stringValue = "" }
        signInButton.title = "登录 ChatGPT…"
    }

    private func cancelSignIn() {
        signInGeneration = UUID()
        signInTask?.cancel()
        signInTask = nil
        alert.buttons.first?.isEnabled = true
    }

    @objc private func signIn() {
        if signInTask != nil {
            cancelSignIn()
            applyKind()
            info.stringValue = "已取消登录。"
            return
        }
        guard selectedKind == "chatgpt" else { return }
        let generation = UUID()
        signInGeneration = generation
        info.stringValue = "请在默认浏览器中完成授权。"
        signInButton.title = "取消登录"
        alert.buttons.first?.isEnabled = false
        signInTask = Task { [weak self] in
            guard let self else { return }
            do {
                let prior = try represented.flatMap { $0.kind == "chatgpt" ? try AIOAuth.account(for: $0) : nil }
                let account = try await AIOAuth.signIn(prior: prior, open: openAuthorization)
                guard signInGeneration == generation else { return }
                oauthAccount = account
                info.stringValue = account.email.isEmpty ? "已授权" : "已授权 · " + account.email
            } catch {
                guard signInGeneration == generation else { return }
                info.stringValue = error.localizedDescription
            }
            signInTask = nil
            signInButton.title = "登录 ChatGPT…"
            alert.buttons.first?.isEnabled = true
        }
    }

    @objc private func detectModels() {
        guard let profile = represented else { info.stringValue = "请先保存新连接。"; return }
        info.stringValue = "正在检测模型…"
        Task {
            do {
                var request = BridgeRequest("aiModels")
                request.profileId = profile.id
                request.bearer = try await AIOAuth.bearer(for: profile)
                struct Model: Decodable { let id: String }
                let models: [Model] = try await Bridge.required(request)
                info.stringValue = models.isEmpty ? "连接未提供模型列表" : models.prefix(8).map(\.id).joined(separator: "、")
            } catch { info.stringValue = error.localizedDescription }
        }
    }

    private func form() -> NSView {
        selection.addItems(withTitles: state.profiles.map(\.name) + ["新建连接"])
        selection.target = self
        selection.action = #selector(loadSelection)
        kind.addItems(withTitles: ["Responses API", "Magpie", "ChatGPT OAuth"])
        kind.target = self
        kind.action = #selector(changeKind)
        signInButton.title = "登录 ChatGPT…"
        signInButton.bezelStyle = .rounded
        signInButton.target = self
        signInButton.action = #selector(signIn)
        address.placeholderString = "https://服务地址/v1"
        secret.placeholderString = "密钥保存在 macOS 钥匙串"
        model.placeholderString = "模型 ID"
        effort.placeholderString = "low、medium、high 等"
        modelCheck.title = "检测模型"
        modelCheck.bezelStyle = .rounded
        modelCheck.target = self
        modelCheck.action = #selector(detectModels)
        let pickerRow = NSStackView(views: [selection, modelCheck, signInButton])
        pickerRow.spacing = 8
        let labels: [(String, NSView)] = [
            ("连接", pickerRow), ("名称", name), ("接口", kind), ("地址", address),
            ("默认模型", model), ("默认推理强度", effort), ("密钥", secret), ("", activate)
        ]
        let grid = NSGridView(views: labels.map { [NSTextField(labelWithString: $0.0), $0.1] })
        grid.column(at: 1).xPlacement = .fill
        grid.columnSpacing = 10
        grid.rowSpacing = 5
        address.widthAnchor.constraint(greaterThanOrEqualToConstant: 330).isActive = true
        info.font = .systemFont(ofSize: 11)
        info.textColor = .secondaryLabelColor
        info.maximumNumberOfLines = 2
        let stack = NSStackView(views: [grid, info])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 7
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 460, height: 286))
        stack.translatesAutoresizingMaskIntoConstraints = false
        accessory.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: accessory.topAnchor, constant: 7),
            stack.leadingAnchor.constraint(equalTo: accessory.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: accessory.trailingAnchor),
            info.widthAnchor.constraint(equalTo: accessory.widthAnchor)
        ])
        return accessory
    }
}

@MainActor private final class AIModelDialog: NSObject {
    private let profile: AIProfile
    private let alert = NSAlert()
    private let picker = NSPopUpButton()
    private let model = NSTextField()
    private let effort = NSTextField()
    private let inheritEffort = NSButton(checkboxWithTitle: "跟随连接设置", target: nil, action: nil)
    private let message = NSTextField(wrappingLabelWithString: "")
    private var choices: [AIModelChoice] = []

    init(profile: AIProfile, conversation: AIConversation) {
        self.profile = profile
        super.init()
        alert.messageText = "会话模型"
        alert.informativeText = "模型留空时沿用连接设置。关闭推理强度跟随后留空，由服务决定强度。"
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        model.stringValue = conversation.selectedModelId ?? ""
        model.placeholderString = profile.model.isEmpty ? "默认模型" : profile.model
        effort.stringValue = conversation.selectedReasoningEffort ?? ""
        effort.placeholderString = profile.reasoningEffort.isEmpty ? "默认强度" : profile.reasoningEffort
        inheritEffort.state = conversation.selectedReasoningEffort == nil ? .on : .off
        inheritEffort.target = self
        inheritEffort.action = #selector(toggleInheritedEffort)
        toggleInheritedEffort()
        picker.addItem(withTitle: "选择可用模型")
        picker.target = self
        picker.action = #selector(pickModel)
        picker.isEnabled = false
        let refresh = NSButton(title: "刷新模型列表", target: self, action: #selector(refreshModels))
        let row = NSStackView(views: [picker, refresh])
        row.spacing = 6
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "模型"), model],
            [NSTextField(labelWithString: "推理强度"), effort],
            [NSGridCell.emptyContentView, inheritEffort],
            [NSGridCell.emptyContentView, row]
        ])
        grid.column(at: 1).xPlacement = .fill
        grid.columnSpacing = 9
        grid.rowSpacing = 7
        model.widthAnchor.constraint(greaterThanOrEqualToConstant: 250).isActive = true
        let wrapper = NSView(frame: NSRect(x: 0, y: 0, width: 390, height: 155))
        let stack = NSStackView(views: [grid, message])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        message.font = .systemFont(ofSize: 11)
        message.textColor = .secondaryLabelColor
        message.maximumNumberOfLines = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor),
            stack.topAnchor.constraint(equalTo: wrapper.topAnchor, constant: 5),
            message.widthAnchor.constraint(equalTo: wrapper.widthAnchor)
        ])
        alert.accessoryView = wrapper
    }

    func begin(for window: NSWindow, complete: @escaping (String?, String?) -> Void) {
        alert.beginSheetModal(for: window) { [self] response in
            guard response == .alertFirstButtonReturn else { return }
            let modelID = model.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let selectedEffort = inheritEffort.state == .on ? nil : effort.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            complete(modelID.isEmpty ? nil : modelID, selectedEffort)
        }
    }

    @objc private func toggleInheritedEffort() { effort.isEnabled = inheritEffort.state != .on }

    @objc private func refreshModels() {
        message.stringValue = "正在读取模型列表…"
        Task {
            do {
                var request = BridgeRequest("aiModels")
                request.profileId = profile.id
                request.bearer = try await AIOAuth.bearer(for: profile)
                choices = try await Bridge.required(request)
                picker.removeAllItems()
                picker.addItem(withTitle: "沿用默认模型")
                for model in choices { picker.addItem(withTitle: model.name + " · " + model.id) }
                picker.isEnabled = !choices.isEmpty
                if let index = choices.firstIndex(where: { $0.id == model.stringValue }) {
                    picker.selectItem(at: index + 1)
                }
                message.stringValue = choices.isEmpty ? "连接未提供模型列表。" : ""
            } catch { message.stringValue = error.localizedDescription }
        }
    }

    @objc private func pickModel() {
        let index = picker.indexOfSelectedItem - 1
        guard choices.indices.contains(index) else { model.stringValue = ""; return }
        let selected = choices[index]
        model.stringValue = selected.id
        let options = selected.reasoningEfforts ?? []
        if !effort.stringValue.isEmpty, !options.isEmpty, !options.contains(effort.stringValue) {
            effort.stringValue = selected.defaultReasoningEffort ?? ""
        }
        message.stringValue = options.isEmpty ? "" : "可选推理强度 " + options.joined(separator: "、")
    }
}
