import AppKit

@MainActor final class AIWorkspaceController {
    private let view: AIWorkspaceView
    private weak var window: NSWindow?
    private var root: String?
    private var notebook: AINotebook?
    private var selectedID: String?
    private var draftTask: Task<Void, Never>?
    private var sendTask: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?
    private var draftEdit: DraftEdit?
    private var cleanupTasks: [Task<Void, Never>] = []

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
        view.onStop = { [weak self] in self?.sendTask?.cancel() }
        view.onSettings = { [weak self] in self?.settings() }
        view.onModel = { [weak self] in self?.chooseModel() }
    }

    func show(root newRoot: String) {
        if root == newRoot {
            view.show(notebook, selectedID: selectedID, replaceDraft: false)
            return
        }
        retireActiveWork()
        root = newRoot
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
                dialog.begin(for: window) { [weak self] profile, token, active in
                    self?.saveProfile(profile, token: token, active: active)
                }
            } catch { alert(error) }
        }
    }

    func close() {
        guard root != nil else { return }
        retireActiveWork()
        root = nil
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
        if let sending = sendTask {
            sending.cancel()
            cleanupTasks.append(sending)
            sendTask = nil
        }
        if let draft = draftEdit {
            let task = Task { [weak self] in
                do { _ = try await Self.persist(draft) }
                catch { self?.alert(error) }
            }
            cleanupTasks.append(task)
        }
        draftEdit = nil
    }

    private func load(root: String) async {
        do {
            var request = BridgeRequest("aiNotebook")
            request.root = root
            let value: AINotebook = try await Bridge.required(request)
            guard self.root == root, !Task.isCancelled else { return }
            apply(value, selection: selectedID)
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
                let latest = try await Self.persist(draft)
                guard draftEdit == draft, self.root == draft.root, self.selectedID == draft.conversation else { return }
                draftEdit = nil
                notebook = latest
            } catch is CancellationError {
                return
            } catch {
                view.setActivity("草稿保存失败 · " + error.localizedDescription, sending: false)
            }
        }
    }

    private static func persist(_ draft: DraftEdit) async throws -> AINotebook {
        var request = BridgeRequest("aiDraft")
        request.root = draft.root
        request.conversationId = draft.conversation
        request.text = draft.text
        return try await Bridge.required(request)
    }

    private func flushDraft() async throws {
        draftTask?.cancel()
        if let pending = draftEdit {
            let latest = try await Self.persist(pending)
            if draftEdit == pending { draftEdit = nil; notebook = latest }
        }
    }

    private func select(_ id: String) {
        guard sendTask == nil, id != selectedID else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                try await flushDraft()
                guard let root else { return }
                var request = BridgeRequest("aiNotebook")
                request.root = root
                request.conversationId = id
                let value: AINotebook = try await Bridge.required(request)
                guard self.root == root else { return }
                apply(value, selection: id)
            } catch { alert(error) }
        }
    }

    private func newConversation() {
        guard sendTask == nil, let root else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                try await flushDraft()
                var request = BridgeRequest("aiNew")
                request.root = root
                let value: AINotebook = try await Bridge.required(request)
                if self.root == root { apply(value) }
            } catch { alert(error) }
        }
    }

    private func send(_ text: String) {
        guard sendTask == nil, let root, let conversation = selectedID else { return }
        view.setActivity("正在连接…", sending: true, pending: text)
        sendTask = Task { [weak self] in
            guard let self else { return }
            defer { if self.root == root { sendTask = nil } }
            do {
                try await flushDraft()
                let profiles: AIProfiles = try await Bridge.required(BridgeRequest("aiProfiles"))
                guard let profile = profiles.active else {
                    view.setActivity("请先在 AI 设置中启用一个连接", sending: false)
                    settings()
                    return
                }
                var request = BridgeRequest("aiSend")
                request.root = root
                request.conversationId = conversation
                request.text = text
                request.profileId = profile.id
                request.bearer = try AIKeychain.read(profile: profile)
                view.setActivity("正在等待答复…", sending: true, pending: text)
                let value: AINotebook = try await Bridge.streaming(request) { [weak self] event in
                    guard let self, self.root == root else { return }
                    view.receive(event)
                }
                guard self.root == root else { return }
                apply(value, selection: conversation)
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

    private func saveProfile(_ profile: AIProfile?, token: String, active: Bool) {
        Task { [weak self] in
            guard let self else { return }
            do {
                if let profile {
                    if !token.isEmpty { try AIKeychain.write(token, profile: profile) }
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

@MainActor private final class AIProfileDialog: NSObject {
    private let state: AIProfiles
    private let alert = NSAlert()
    private let selection = NSPopUpButton()
    private let kind = NSPopUpButton()
    private let name = NSTextField()
    private let address = NSTextField()
    private let model = NSTextField()
    private let effort = NSTextField()
    private let secret = NSSecureTextField()
    private let info = NSTextField(wrappingLabelWithString: "")
    private let activate = NSButton(checkboxWithTitle: "启用此连接", target: nil, action: nil)

    init(state: AIProfiles) {
        self.state = state
        super.init()
        alert.messageText = "AI 设置"
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "停用全部")
        alert.accessoryView = form()
        selection.selectItem(at: state.profiles.firstIndex(where: { $0.id == state.activeProfileId }) ?? 0)
        loadSelection()
    }

    func begin(for window: NSWindow, complete: @escaping (AIProfile?, String, Bool) -> Void) {
        alert.beginSheetModal(for: window) { [self] response in
            if response == .alertThirdButtonReturn { complete(nil, "", false); return }
            guard response == .alertFirstButtonReturn else { return }
            let endpoint = address.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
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
            let profile = AIProfile(id: represented?.id ?? UUID().uuidString, name: title, baseUrl: endpoint,
                                    model: model.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
                                    reasoningEffort: effort.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
                                    kind: kind.indexOfSelectedItem == 1 ? "magpie" : "responses")
            complete(profile, secret.stringValue.trimmingCharacters(in: .whitespacesAndNewlines), activate.state == .on)
        }
    }

    private var represented: AIProfile? {
        let index = selection.indexOfSelectedItem
        return state.profiles.indices.contains(index) ? state.profiles[index] : nil
    }

    @objc private func loadSelection() {
        let profile = represented
        kind.selectItem(at: profile?.kind == "magpie" ? 1 : 0)
        name.stringValue = profile?.name ?? ""
        address.stringValue = profile?.baseUrl ?? ""
        model.stringValue = profile?.model ?? ""
        effort.stringValue = profile?.reasoningEffort ?? ""
        secret.stringValue = ""
        activate.state = profile == nil || profile?.id == state.activeProfileId ? .on : .off
        info.stringValue = ""
    }

    @objc private func detectModels() {
        guard let profile = represented else { info.stringValue = "请先保存新连接。"; return }
        info.stringValue = "正在检测模型…"
        Task {
            do {
                var request = BridgeRequest("aiModels")
                request.profileId = profile.id
                request.bearer = try AIKeychain.read(profile: profile)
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
        kind.addItems(withTitles: ["Responses API", "Magpie"])
        address.placeholderString = "https://服务地址/v1"
        secret.placeholderString = "密钥保存在 macOS 钥匙串"
        model.placeholderString = "模型 ID"
        effort.placeholderString = "low、medium、high 等"
        let models = NSButton(title: "检测模型", target: self, action: #selector(detectModels))
        let pickerRow = NSStackView(views: [selection, models])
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
                request.bearer = try AIKeychain.read(profile: profile)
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
