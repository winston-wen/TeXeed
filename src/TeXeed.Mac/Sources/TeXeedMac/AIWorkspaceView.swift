import AppKit
import Security

struct AIProfile: Codable {
    let id: String
    var name: String
    var baseUrl: String
    var model: String
    var reasoningEffort: String
    var kind: String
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
}

struct AITurn: Decodable {
    let id: String
    let question: String
    let answer: String
    let incomplete: Bool
    let error: String?
}

struct AIConversation: Decodable {
    let id: String
    let title: String
    let draft: String
    let turns: [AITurn]
    let selectedModelId: String?
    let selectedReasoningEffort: String?
}

struct AINotebook: Decodable {
    let activeConversationId: String
    let conversations: [AIConversation]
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

@MainActor final class AIWorkspaceView: NSView, NSTextViewDelegate {
    var onSelect: ((String) -> Void)?
    var onNew: (() -> Void)?
    var onDraft: ((String) -> Void)?
    var onSend: ((String) -> Void)?
    var onStop: (() -> Void)?
    var onSettings: (() -> Void)?
    var onModel: (() -> Void)?
    private let conversationMenu = NSPopUpButton()
    private let transcript = NSTextView()
    private let reading = NSScrollView()
    private let composer = AIComposer()
    private let status = NSTextField(labelWithString: "")
    private let newButton = ActionButton("新对话", symbol: "plus", fire: {})
    private let settingsButton = ActionButton("AI 设置", symbol: "gearshape", fire: {})
    private let modelButton = ActionButton("默认模型", fire: {})
    private let sendButton = ActionButton("发送", symbol: "arrow.up.circle.fill", fire: {})
    private let stopButton = ActionButton("停止", symbol: "stop.circle.fill", fire: {})
    private var current: AIConversation?
    private var displayedIDs: [String] = []
    private var loadingDraft = false
    private var pendingQuestion: String?
    private var pendingOrder: [String] = []
    private var pendingSegments: [String: String] = [:]
    private var pendingRedraw: Task<Void, Never>?
    private var palette = Palette(dark: true)

    override init(frame: NSRect) {
        super.init(frame: frame)
        build()
        applyTheme(dark: true)
    }

    required init?(coder: NSCoder) { nil }

    func applyTheme(dark: Bool) {
        palette = Palette(dark: dark)
        paint(self, palette.editor)
        transcript.backgroundColor = palette.editor
        composer.backgroundColor = palette.sidebar
        composer.textColor = palette.ink
        composer.insertionPointColor = palette.ink
        status.textColor = palette.muted
        for button in [newButton, settingsButton, modelButton, sendButton, stopButton] {
            button.contentTintColor = button === sendButton ? palette.accent : palette.muted
        }
        renderTranscript(scrollToEnd: false)
    }

    func show(_ notebook: AINotebook?, selectedID: String? = nil, replaceDraft: Bool = true) {
        let selected = selectedID ?? notebook?.activeConversationId
        displayedIDs = notebook?.conversations.map(\.id) ?? []
        conversationMenu.removeAllItems()
        for item in notebook?.conversations ?? [] {
            conversationMenu.addItem(withTitle: item.title.isEmpty ? "新对话" : item.title)
        }
        if let selected, let index = displayedIDs.firstIndex(of: selected) { conversationMenu.selectItem(at: index) }
        let chosen = conversationMenu.indexOfSelectedItem
        let next = chosen >= 0 ? notebook?.conversations[chosen] : nil
        let replacingConversation = next?.id != current?.id
        current = next
        let model = next?.selectedModelId.flatMap { $0.isEmpty ? nil : $0 } ?? "默认模型"
        let effort = next?.selectedReasoningEffort.flatMap { $0.isEmpty ? nil : $0 }
        modelButton.title = effort.map { model + " · " + $0 } ?? model
        modelButton.toolTip = "此会话的模型与推理强度"
        modelButton.isEnabled = next != nil && stopButton.isHidden
        if replaceDraft || replacingConversation {
            loadingDraft = true
            let draft = next?.draft ?? ""
            if composer.string != draft { composer.string = draft }
            loadingDraft = false
        }
        composer.isEditable = next != nil && stopButton.isHidden
        renderTranscript(scrollToEnd: true)
        refreshSend()
    }

    func setActivity(_ text: String, sending: Bool, pending: String? = nil) {
        status.stringValue = text
        if pendingQuestion != pending {
            pendingQuestion = pending
            pendingSegments.removeAll()
            pendingOrder.removeAll()
            pendingRedraw?.cancel()
            pendingRedraw = nil
            renderTranscript(scrollToEnd: true)
        }
        composer.isEditable = !sending && current != nil
        stopButton.isHidden = !sending
        sendButton.isHidden = sending
        newButton.isEnabled = !sending
        modelButton.isEnabled = !sending && current != nil
        conversationMenu.isEnabled = !sending
        refreshSend()
    }

    func receive(_ progress: BridgeProgress) {
        switch progress.event {
        case "status":
            status.stringValue = progress.text ?? ""
        case "delta":
            guard let id = progress.id else { return }
            if progress.reset == true {
                pendingSegments.removeValue(forKey: id)
                pendingOrder.removeAll { $0 == id }
            } else {
                if pendingSegments[id] == nil { pendingOrder.append(id) }
                let text = progress.text ?? ""
                if progress.append == true { pendingSegments[id, default: ""].append(text) }
                else { pendingSegments[id] = text }
            }
            guard pendingRedraw == nil else { return }
            pendingRedraw = Task { [weak self] in
                do {
                    try await Task.sleep(for: .milliseconds(60))
                    guard let self else { return }
                    pendingRedraw = nil
                    let nearEnd = reading.documentVisibleRect.maxY + 45 >= transcript.bounds.maxY
                    renderTranscript(scrollToEnd: nearEnd)
                } catch { return }
            }
        default: break
        }
    }

    var draft: String { composer.string }

    private func build() {
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 0
        addPinned(root, to: self)
        let bar = NSStackView(views: [conversationMenu, NSView(), newButton, settingsButton])
        bar.edgeInsets = NSEdgeInsets(top: 4, left: 12, bottom: 4, right: 10)
        bar.orientation = .horizontal
        bar.heightAnchor.constraint(equalToConstant: 38).isActive = true
        bar.alignment = .centerY
        attach(bar, to: root)

        transcript.isEditable = false
        transcript.isRichText = true
        transcript.textContainerInset = NSSize(width: 14, height: 14)
        transcript.textContainer?.widthTracksTextView = true
        transcript.isVerticallyResizable = true
        transcript.autoresizingMask = [.width]
        reading.hasVerticalScroller = true
        reading.drawsBackground = false
        reading.documentView = transcript
        reading.setContentHuggingPriority(.defaultLow, for: .vertical)
        attach(reading, to: root)

        let input = NSScrollView()
        input.hasVerticalScroller = true
        input.drawsBackground = false
        composer.isRichText = false
        composer.allowsUndo = true
        composer.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        composer.textContainerInset = NSSize(width: 11, height: 7)
        composer.textContainer?.widthTracksTextView = true
        composer.isVerticallyResizable = true
        composer.autoresizingMask = [.width]
        composer.delegate = self
        composer.setAccessibilityLabel("AI 对话输入")
        input.documentView = composer
        attach(input, to: root)
        input.heightAnchor.constraint(equalToConstant: 77).isActive = true

        let footer = NSStackView(views: [status, NSView(), modelButton, stopButton, sendButton])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.edgeInsets = NSEdgeInsets(top: 3, left: 12, bottom: 3, right: 9)
        footer.heightAnchor.constraint(equalToConstant: 32).isActive = true
        status.font = .systemFont(ofSize: 11)
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        attach(footer, to: root)
        conversationMenu.target = self
        conversationMenu.action = #selector(selectConversation)
        newButton.fire = { [weak self] in self?.onNew?() }
        settingsButton.fire = { [weak self] in self?.onSettings?() }
        modelButton.fire = { [weak self] in self?.onModel?() }
        stopButton.fire = { [weak self] in self?.onStop?() }
        sendButton.fire = { [weak self] in self?.send() }
        composer.submit = { [weak self] in self?.send() }
        stopButton.isHidden = true
    }

    private func attach(_ view: NSView, to stack: NSStackView) {
        stack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func renderTranscript(scrollToEnd: Bool) {
        let result = NSMutableAttributedString()
        for (number, turn) in (current?.turns ?? []).enumerated() {
            let label = NSAttributedString(string: "[\(number + 1)]  " + turn.question + "\n\n", attributes: [
                .font: NSFont.systemFont(ofSize: 16, weight: .medium), .foregroundColor: palette.accent
            ])
            result.append(label)
            let style = NSMutableParagraphStyle()
            style.lineSpacing = 4
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 16), .foregroundColor: palette.ink, .paragraphStyle: style
            ]
            result.append(NSAttributedString(string: turn.answer + "\n\n", attributes: attributes))
            if turn.incomplete {
                result.append(NSAttributedString(string: (turn.error ?? "此轮尚未完成") + "\n\n", attributes: [
                    .font: NSFont.systemFont(ofSize: 12), .foregroundColor: palette.muted
                ]))
            }
        }
        if let pendingQuestion {
            result.append(NSAttributedString(string: pendingQuestion + "\n\n", attributes: [
                .font: NSFont.systemFont(ofSize: 16, weight: .medium), .foregroundColor: palette.accent
            ]))
            let answer = pendingOrder.compactMap { pendingSegments[$0] }.joined()
            result.append(NSAttributedString(string: answer + "\n", attributes: [
                .font: NSFont.systemFont(ofSize: 16), .foregroundColor: palette.ink
            ]))
        }
        transcript.textStorage?.setAttributedString(result)
        if scrollToEnd { transcript.scrollRangeToVisible(NSRange(location: result.length, length: 0)) }
    }

    @objc private func selectConversation() {
        let index = conversationMenu.indexOfSelectedItem
        if displayedIDs.indices.contains(index) { onSelect?(displayedIDs[index]) }
    }

    func textDidChange(_ notification: Notification) {
        guard !loadingDraft else { return }
        refreshSend()
        onDraft?(composer.string)
    }

    private func refreshSend() {
        sendButton.isEnabled = current != nil && !composer.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func send() {
        guard !sendButton.isHidden, sendButton.isEnabled else { return }
        onSend?(composer.string)
    }
}

@MainActor private final class AIComposer: NSTextView {
    var submit: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if (event.keyCode == 36 || event.keyCode == 76), modifiers == .command,
           window?.firstResponder === self {
            submit?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
