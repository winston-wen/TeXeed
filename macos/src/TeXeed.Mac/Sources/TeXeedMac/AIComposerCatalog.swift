import AppKit

enum AIComposerChoiceKind {
    case model
    case effort
}

struct AIComposerChoice {
    let id: String
    let label: String
    var isAvailable = true
    var help: String? = nil
    var startsGroup = false
    var shortcut: String? = nil
    var checked = false
    var subchoices: [Self] = []

    static func adjacent(in options: [Self], to selected: String?, step: Int) -> Self? {
        let index = options.firstIndex { $0.id == selected } ?? (step > 0 ? -1 : options.count)
        let next = index + step
        guard options.indices.contains(next), options[next].isAvailable else { return nil }
        return options[next]
    }
}

struct AIActiveModelCatalog: Decodable {
    let profile: AIProfile
    let models: [AIModelChoice]
}

struct AIComposerCatalog {
    let profile: AIProfile
    let models: [AIModelChoice]

    func choices(_ kind: AIComposerChoiceKind, for conversation: AIConversation?) -> [AIComposerChoice] {
        let selected = selectedID(kind, for: conversation)
        var options: [AIComposerChoice]
        switch kind {
        case .model:
            options = models.map { .init(id: $0.id, label: $0.name) }
        case .effort:
            let model = model(for: conversation)
            let efforts = model?.effortChoices ?? [.init(value: "", name: "服务端默认")]
            options = efforts.map { .init(id: $0.value, label: $0.name) }
        }
        if let selected, !selected.isEmpty, !options.contains(where: { $0.id == selected }) {
            let name = kind == .effort ? Self.label(selected, fallback: selected) : selected
            options.append(.init(id: selected, label: name + "（当前不可用）", isAvailable: false))
        }
        return options
    }

    func selectedID(_ kind: AIComposerChoiceKind, for conversation: AIConversation?) -> String? {
        let model = conversation?.selectedModelId ?? profile.model
        switch kind {
        case .model:
            return model.isEmpty ? nil : model
        case .effort:
            return conversation?.selectedReasoningEffort ?? (model == profile.model ? profile.reasoningEffort : "")
        }
    }

    func preference(_ kind: AIComposerChoiceKind, id: String, conversation: AIConversation?) -> (model: String, effort: String)? {
        switch kind {
        case .model:
            guard let model = models.first(where: { $0.id == id }) else { return nil }
            let current = selectedID(.effort, for: conversation) ?? ""
            return (model.id, model.effortChoices?.contains(where: { $0.value == current }) == true ? current : "")
        case .effort:
            guard let model = model(for: conversation), model.effortChoices?.contains(where: { $0.value == id }) == true else {
                return nil
            }
            return (model.id, id)
        }
    }

    func problem(for conversation: AIConversation?) -> String? {
        guard !models.isEmpty, selectedID(.model, for: conversation) != nil else { return nil }
        guard let model = model(for: conversation) else {
            return "当前会话选择的模型暂不可用，请刷新模型或选择其他模型。"
        }
        let effort = selectedID(.effort, for: conversation) ?? ""
        guard effort.isEmpty || model.effortChoices?.contains(where: { $0.value == effort }) == true else {
            return "当前会话的推理强度暂不可用，请重新选择。"
        }
        return nil
    }

    func displayedChoice(_ kind: AIComposerChoiceKind, for conversation: AIConversation?) -> AIComposerChoice? {
        guard let id = selectedID(kind, for: conversation) else { return nil }
        switch kind {
        case .model:
            if let model = model(for: conversation) { return .init(id: id, label: model.name) }
            return .init(id: id, label: id + "（当前不可用）", isAvailable: false)
        case .effort:
            if let effort = model(for: conversation)?.effortChoices?.first(where: { $0.value == id }) {
                return .init(id: id, label: effort.name)
            }
            if id.isEmpty { return .init(id: id, label: "服务端默认") }
            return .init(id: id, label: Self.label(id, fallback: id) + "（当前不可用）", isAvailable: false)
        }
    }

    func effortTooltip(for conversation: AIConversation?) -> String {
        if profile.kind == "agy", selectedID(.effort, for: conversation)?.isEmpty != false {
            if let value = model(for: conversation)?.defaultReasoningEffort, !value.isEmpty {
                return "使用 Antigravity CLI 的默认推理强度：" + Self.label(value, fallback: value)
            }
            return "使用 Antigravity CLI 的默认推理强度。"
        }
        if let selected = selectedID(.effort, for: conversation), !selected.isEmpty {
            return "本次请求明确使用：" + Self.label(selected, fallback: selected)
        }
        if let value = model(for: conversation)?.defaultReasoningEffort, !value.isEmpty {
            return "不发送 reasoning.effort，由服务端决定。模型目录默认值：" + Self.label(value, fallback: value)
        }
        return "不发送 reasoning.effort，由服务端决定。模型目录未报告默认强度。"
    }

    static func label(_ id: String, fallback: String) -> String {
        ["none": "不推理", "minimal": "最少", "low": "低", "medium": "中",
         "high": "高", "xhigh": "很高", "max": "最高"][id] ?? fallback
    }

    func model(for conversation: AIConversation?) -> AIModelChoice? {
        let selected = selectedID(.model, for: conversation)
        return models.first { $0.id == selected }
    }
}


@MainActor final class AIComposerModelDirectory {
    private let panes = NSHashTable<AIWorkspaceView>.weakObjects()
    private var pending: Task<AIComposerCatalog?, Error>?
    private var profileResolved = false
    var disconnected: Bool { profileResolved && profile == nil }
    private(set) var catalog: AIComposerCatalog?
    private(set) var profile: AIProfile?
    private(set) var revision = 0

    func attach(_ pane: AIWorkspaceView) {
        panes.add(pane)
        pane.showComposerCatalog(catalog)
        pane.showComposerConnection(profile?.name)
    }

    func contextWindows(for profile: AIProfile) -> [String: Int64]? {
        guard let catalog, profile == catalog.profile else { return nil }
        let windows = catalog.models.compactMap { model -> (String, Int64)? in
            guard let window = model.contextWindow, window > 0 else { return nil }
            return (model.id, window)
        }
        return windows.isEmpty ? nil : Dictionary(uniqueKeysWithValues: windows)
    }

    func profileChanged(_ profile: AIProfile?, credentialsChanged: Bool) {
        guard credentialsChanged || self.profile != profile || pending != nil else { return }
        cancelLoad()
        publishProfile(profile, notify: true)
        publish(nil)
        if profile != nil, panes.allObjects.contains(where: { $0.window != nil }) { _ = load() }
    }

    func load(refresh: Bool = false) -> Task<AIComposerCatalog?, Error> {
        if refresh { cancelLoad() }
        if let pending { return pending }
        let attempt = revision
        let task = Task<AIComposerCatalog?, Error> { [weak self] in
            defer { if let self, revision == attempt { pending = nil } }
            let profiles: AIProfiles = try await Bridge.required(BridgeRequest("aiProfiles"))
            try Task.checkCancellation()
            if let self, revision == attempt { publishProfile(profiles.active) }
            guard let profile = profiles.active else { return nil }
            var request = BridgeRequest("aiModels")
            request.profileId = profile.id
            request.syncActiveModelDefaults = true
            request.bearer = try await AIOAuth.bearer(for: profile)
            let active: AIActiveModelCatalog = try await Bridge.required(request)
            try Task.checkCancellation()
            let catalog = AIComposerCatalog(profile: active.profile, models: active.models)
            if let self, revision == attempt {
                publishProfile(active.profile)
                publish(catalog)
            }
            return catalog
        }
        pending = task
        return task
    }

    private func cancelLoad() {
        revision += 1
        pending?.cancel()
        pending = nil
    }

    private func publishProfile(_ profile: AIProfile?, notify: Bool = false) {
        guard !profileResolved || self.profile != profile else { return }
        profileResolved = true
        self.profile = profile
        for pane in panes.allObjects { pane.showComposerConnection(profile?.name, resolved: notify) }
    }

    private func publish(_ catalog: AIComposerCatalog?) {
        self.catalog = catalog
        for pane in panes.allObjects { pane.showComposerCatalog(catalog) }
    }
}
