import Foundation

enum AIComposerChoiceKind {
    case model
    case effort
}

struct AIComposerChoice {
    let id: String
    let label: String
    var isAvailable = true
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

    func effortTooltip(for conversation: AIConversation?) -> String {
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

    private func model(for conversation: AIConversation?) -> AIModelChoice? {
        let selected = selectedID(.model, for: conversation)
        return models.first { $0.id == selected }
    }
}
