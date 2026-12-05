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
    var onRetry: ((String) -> Void)?
    var onPracticeEdit: ((String, AIPracticeEdit) -> Void)?
    var onPracticeAttachment: ((String, AIPracticeEdit, String) -> Void)?
    var onPracticeAction: ((String, AIPracticePanel.Action) -> Void)?
    var onStop: (() -> Void)?
    var onSettings: (() -> Void)?
    var onModel: (() -> Void)?
    var onPermissions: (() -> Void)?
    var onRelationships: (() -> Void)?
    var onAddAttachment: ((String) -> Void)?
    var onPasteAttachments: (([AIAttachmentInput]) -> Void)?
    var onMention: ((AIAttachmentInput, String, String) -> Void)?
    var onAttachments: ((NSView) -> Void)?
    var onReferences: ((NSView) -> Void)?
    var onAnswerAnnotation: ((AIAnswerSelection, NSRect) -> Void)?
    var onAnnotationModeChanged: (() -> Void)?
    var onFollowUp: ((AIAnswerSelection) -> Void)?
    var onBranchOrigin: (() -> Void)?
    var onOpenReference: ((AIReference) -> Void)?
    var onEditAnswer: ((String, String?) -> Void)?
    var onAIRevise: ((String) -> Void)?
    var onRevisionHistory: ((String) -> Void)?
    private let conversationMenu = NSPopUpButton()
    private let transcript = AIReadingTextView()
    private let reading = NSScrollView()
    private let readerSurface = NSView()
    private weak var revisionSurface: AIRevisionPanel?
    private let composer = AIComposer()
    private let mentions = AIMentionPicker()
    private var mentionRoot: String?
    private var mentionContents: [AIMentionCandidate]?
    private var mentionScan: Task<[AIMentionCandidate], Never>?
    private var mentionLookup: Task<Void, Never>?
    private let status = NSTextField(labelWithString: "")
    private let newButton = ActionButton("新对话", symbol: "plus", fire: {})
    private let settingsButton = ActionButton("AI 设置", symbol: "gearshape", fire: {})
    private let modelButton = ActionButton("默认模型", fire: {})
    private let sendButton = ActionButton("发送", symbol: "arrow.up.circle.fill", fire: {})
    private let stopButton = ActionButton("停止", symbol: "stop.circle.fill", fire: {})
    private let addAttachment = ActionButton("添加附件", symbol: "plus.circle", fire: {})
    private let attachmentsButton = ActionButton("附件", fire: {})
    private let referencesButton = ActionButton("引用", fire: {})
    private let relationButton = ActionButton("会话关系", symbol: "point.3.connected.trianglepath.dotted", fire: {})
    private let sourceButton = ActionButton("返回追问出处", symbol: "arrow.up.left", fire: {})
    private let permissionButton = ActionButton("会话权限", symbol: "lock", fire: {})
    private var visibleReferences: [String: AIReference] = [:]
    private var bodySpans: [BodySpan] = []
    private let formulaAssets = AIReadingMath()
    private let equationPopover = NSPopover()
    private weak var equationImage: NSImageView?
    private var equationDestinations: [String: AIFormulaTarget] = [:]
    private var formulaRun: Task<Void, Never>?
    private var practicePanels: [String: AIPracticePanel] = [:]
    private var practicePlacements: [(Int, NSView, NSSize)] = []
    private var practiceLayout: Task<Void, Never>?
    private var answerSpans: [(id: String, range: NSRange)] = []
    private var viewportByConversation: [String: NSPoint] = [:]
    private var turnMenuAnchor = 0

    private struct BodySpan {
        let turn: String
        let segment: AIAnswerSegment
        let range: NSRange
        let source: NSRange
        var atom = false

        func rawRange(_ visible: NSRange) -> NSRange {
            atom ? source : NSRange(location: source.location + visible.location - range.location, length: visible.length)
        }

        func visibleRange(_ raw: NSRange) -> NSRange {
            atom ? range : NSRange(location: range.location + raw.location - source.location, length: raw.length)
        }
    }
    private var current: AIConversation?
    private var displayedIDs: [String] = []
    private var loadingDraft = false
    private var pendingQuestion: String?
    private var retryingTurn: String?
    private var continuingPractice = false
    private var isSending = false
    private var pendingOrder: [String] = []
    private var pendingSegments: [String: String] = [:]
    private var pendingRedraw: Task<Void, Never>?
    private var palette = Palette(dark: true)

    override init(frame: NSRect) {
        super.init(frame: frame)
        build()
        formulaAssets.onReady = { [weak self] specs in self?.refreshFormulaAttachments(specs) }
        equationPopover.behavior = .transient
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
        for button in [newButton, settingsButton, modelButton, sendButton, stopButton, addAttachment, attachmentsButton, referencesButton, relationButton, sourceButton, permissionButton] {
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
        let transcriptChanged = replacingConversation || next?.turns != current?.turns ||
            next?.children != current?.children || next?.branchAnchor != current?.branchAnchor
        if replacingConversation { mentions.dismiss(); equationPopover.close() }
        if replacingConversation, let previous = current?.id {
            viewportByConversation[previous] = reading.contentView.bounds.origin
            cancelAnnotation()
        }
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
        composer.isEditable = next != nil
        referencesButton.title = "引用" + (next?.references.isEmpty == false ? " · \(next!.references.count)" : "")
        attachmentsButton.title = "附件" + (next?.attachments.isEmpty == false ? " · \(next!.attachments.count)" : "")
        permissionButton.toolTip = next?.permission.label ?? "会话权限"
        sourceButton.isHidden = next?.branchAnchor == nil
        for control in [referencesButton, attachmentsButton, addAttachment, relationButton, permissionButton] { control.isEnabled = next != nil }
        if transcriptChanged { renderTranscript(scrollToEnd: false) }
        if replacingConversation {
            reading.contentView.scroll(to: next.flatMap { viewportByConversation[$0.id] } ?? .zero)
            reading.reflectScrolledClipView(reading.contentView)
        }
        refreshSend()
    }

    func setActivity(_ text: String, sending: Bool, pending: String? = nil, retrying: String? = nil,
                     continuingPractice: Bool = false) {
        status.stringValue = text
        let previousSending = isSending
        isSending = sending
        if previousSending != sending {
            for turn in current?.turns ?? [] {
                if let form = turn.form { practicePanels[turn.id]?.apply(form, busy: sending) }
            }
        }
        if pendingQuestion != pending || retryingTurn != retrying || self.continuingPractice != continuingPractice {
            pendingQuestion = pending
            retryingTurn = retrying
            self.continuingPractice = continuingPractice
            pendingSegments.removeAll()
            pendingOrder.removeAll()
            pendingRedraw?.cancel()
            pendingRedraw = nil
            renderTranscript(scrollToEnd: true)
        } else if previousSending != sending, current?.turns.last?.canRetry == true {
            renderTranscript(scrollToEnd: false)
        }
        composer.isEditable = current != nil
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

    @discardableResult func clearDraft(ifMatching submitted: String) -> Bool {
        guard composer.string.trimmingCharacters(in: .whitespacesAndNewlines) == submitted.trimmingCharacters(in: .whitespacesAndNewlines)
            else { return false }
        loadingDraft = true
        composer.string = ""
        loadingDraft = false
        refreshSend()
        return true
    }

    private func build() {
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 0
        addPinned(root, to: self)
        let bar = NSStackView(views: [conversationMenu, NSView(), sourceButton, relationButton, newButton, settingsButton])
        bar.edgeInsets = NSEdgeInsets(top: 4, left: 12, bottom: 4, right: 10)
        bar.orientation = .horizontal
        bar.heightAnchor.constraint(equalToConstant: 38).isActive = true
        bar.alignment = .centerY
        attach(bar, to: root)

        transcript.isEditable = false
        transcript.isRichText = true
        transcript.delegate = self
        transcript.contextMenu = { [weak self] event in self?.answerMenu(event) }
        transcript.annotationSelected = { [weak self] in self?.annotateAnswer() }
        transcript.annotationCancelled = { [weak self] in self?.cancelAnnotation() }
        transcript.onLayout = { [weak self] in self?.schedulePracticeLayout() }
        transcript.setAccessibilityLabel("AI 回答阅读区")
        transcript.textContainerInset = NSSize(width: 14, height: 14)
        transcript.textContainer?.widthTracksTextView = true
        transcript.isVerticallyResizable = true
        transcript.autoresizingMask = [.width]
        reading.hasVerticalScroller = true
        reading.drawsBackground = false
        reading.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(updateVisibleFormulas),
                                               name: NSView.boundsDidChangeNotification, object: reading.contentView)
        reading.documentView = transcript
        reading.setContentHuggingPriority(.defaultLow, for: .vertical)
        readerSurface.setContentHuggingPriority(.defaultLow, for: .vertical)
        attach(readerSurface, to: root)
        addPinned(reading, to: readerSurface)

        let references = NSStackView(views: [referencesButton, attachmentsButton, NSView()])
        references.orientation = .horizontal
        references.spacing = 12
        references.edgeInsets = NSEdgeInsets(top: 3, left: 10, bottom: 2, right: 8)
        references.alignment = .centerY
        attach(references, to: root)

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
        mentions.attach(to: self, above: input)
        mentions.onChoose = { [weak self] in self?.insertMention($0) }
        composer.mentionKey = { [weak self] in self?.mentions.handle($0) ?? false }
        composer.endMentions = { [weak self] in self?.mentions.dismiss() }
        input.heightAnchor.constraint(equalToConstant: 77).isActive = true

        let footer = NSStackView(views: [addAttachment, permissionButton, status, NSView(), modelButton, stopButton, sendButton])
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
        composer.addAttachments = { [weak self] in self?.onPasteAttachments?($0) }
        addAttachment.fire = { [weak self] in self?.showAttachmentMenu() }
        attachmentsButton.fire = { [weak self] in if let self { onAttachments?(attachmentsButton) } }
        referencesButton.fire = { [weak self] in if let self { onReferences?(referencesButton) } }
        relationButton.fire = { [weak self] in self?.onRelationships?() }
        permissionButton.fire = { [weak self] in self?.onPermissions?() }
        sourceButton.fire = { [weak self] in self?.onBranchOrigin?() }
        stopButton.isHidden = true
    }

    func setRevisionPanel(_ panel: AIRevisionPanel?) {
        revisionSurface?.removeFromSuperview()
        revisionSurface = panel
        if panel != nil { cancelAnnotation() }
        reading.isHidden = panel != nil
        if let panel {
            addPinned(panel, to: readerSurface)
            panel.focusEditor()
        }
    }

    private func attach(_ view: NSView, to stack: NSStackView) {
        stack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func renderTranscript(scrollToEnd: Bool) {
        let savedOrigin = reading.contentView.bounds.origin
        let savedSelection = transcript.selectedRange()
        let result = NSMutableAttributedString()
        visibleReferences.removeAll(keepingCapacity: true)
        bodySpans.removeAll(keepingCapacity: true)
        equationDestinations.removeAll(keepingCapacity: true)
        let previousPractice = practicePlacements.map { $0.1 }
        practicePlacements.removeAll(keepingCapacity: true)
        let activePractice = Set((current?.turns ?? []).filter { $0.form != nil }.map(\.id))
        practicePanels = practicePanels.filter { activePractice.contains($0.key) }
        answerSpans.removeAll(keepingCapacity: true)
        let bodyFont = NSFont(name: "IBMPlexSans", size: 18) ?? .systemFont(ofSize: 18)
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = 28.125
        let body: [NSAttributedString.Key: Any] = [.font: bodyFont, .foregroundColor: palette.ink, .paragraphStyle: style]
        let metadata: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12.8), .foregroundColor: palette.muted]
        let question: [NSAttributedString.Key: Any] = [.font: bodyFont, .foregroundColor: palette.accent, .paragraphStyle: style]
        func append(_ content: String, _ attributes: [NSAttributedString.Key: Any]) {
            result.append(NSAttributedString(string: content, attributes: attributes))
        }
        if let anchor = current?.branchAnchor {
            var link = metadata
            link[.link] = "texeed-origin"
            append("追问出处  →\n", link)
            appendQuotedPreview(anchor, to: result, attributes: body)
            append("\n\n", body)
        }
        for (number, turn) in (current?.turns ?? []).enumerated() {
            append("[\(number + 1)]  ", question)
            append(turn.sentTime + "\n", metadata)
            let userText = turn.prompt ?? turn.question
            if !userText.isEmpty { append(userText + "\n", body) }
            for (idx, reference) in turn.references.enumerated() {
                let key = "\(turn.id):\(idx)"
                visibleReferences[key] = reference
                var link = metadata
                link[.link] = "texeed-reference:" + key
                let snippet = reference.summary.replacingOccurrences(of: "\n", with: " ")
                append("↗ " + reference.title + (snippet.isEmpty ? "" : " · " + String(snippet.prefix(88))) + "\n", link)
            }
            if !turn.attachmentNames.isEmpty { append("附件  " + turn.attachmentNames.joined(separator: "、") + "\n", metadata) }
            append("\n", body)
            let turnStart = result.length
            if turn.id == retryingTurn, !continuingPractice {
                append(pendingOrder.compactMap { pendingSegments[$0] }.joined(), body)
                append("\n", body)
                continue
            }
            let practice = turn.form.map { practicePanel(turn: turn.id, state: $0) }
            for (index, segment) in turn.segments.enumerated() {
                if index > 0 { append("\n\n", body) }
                let branches = (current?.children ?? []).filter { $0.anchor.turnId == turn.id && ($0.anchor.segmentId == segment.id || segment.linkOffsets?[$0.id] != nil) }
                let links = branches.compactMap { branch -> (Int, AIBranchLink)? in
                    let offset = segment.linkOffsets?[branch.id] ?? self.anchorRange(branch.anchor, in: segment)?.upperBound
                    return offset.map { ($0, branch) }
                }.sorted { $0.0 < $1.0 }
                let fields = turn.form?.blocks.first(where: { $0.segmentId == segment.id })?.fields ?? []
                appendAnswer(turn: turn.id, segment: segment, links: links, fields: fields, practice: practice,
                             to: result, attributes: body)

            }
            if turn.segments.isEmpty, !turn.answer.isEmpty { append(turn.answer, body) }
            if turn.id == retryingTurn, continuingPractice {
                let continuation = pendingOrder.compactMap { pendingSegments[$0] }.joined()
                if !continuation.isEmpty { append("\n\n" + continuation, body) }
            }
            answerSpans.append((turn.id, NSRange(location: turnStart, length: result.length - turnStart)))
            append("\n", body)
            if let practice, practice.needsFooter {
                let width = max(270, reading.contentSize.width - 36)
                let size = NSSize(width: width, height: 34)
                appendPracticeSpacer(practice, size: size, to: result, attributes: body)
                append("\n", body)
            }
            append((turn.error ?? turn.answerTime) + "\n", metadata)
            if !isSending, turn.id == current?.turns.last?.id, turn.canRetry == true {
                var retry = metadata
                retry[.link] = "texeed-retry:" + turn.id
                append("重试本轮\n", retry)
            }
            append("\n", metadata)
        }
        if let pendingQuestion, retryingTurn == nil {
            append(pendingQuestion + "\n\n", question)
            append(pendingOrder.compactMap { pendingSegments[$0] }.joined() + "\n", body)
        }
        transcript.textStorage?.setAttributedString(result)
        let mounted = Set(practicePlacements.map { ObjectIdentifier($0.1) })
        for view in previousPractice where !mounted.contains(ObjectIdentifier(view)) { view.removeFromSuperview() }
        schedulePracticeLayout()
        if scrollToEnd {
            transcript.scrollRangeToVisible(NSRange(location: result.length, length: 0))
        } else {
            if savedSelection.location <= result.length, NSMaxRange(savedSelection) <= result.length {
                transcript.setSelectedRange(savedSelection)
            }
            reading.contentView.scroll(to: savedOrigin)
            reading.reflectScrolledClipView(reading.contentView)
        }
        updateVisibleFormulas()
    }

    private func practicePanel(turn: String, state: AIPracticeState) -> AIPracticePanel {
        if let panel = practicePanels[turn] {
            panel.apply(state, busy: isSending)
            return panel
        }
        let panel = AIPracticePanel(inline: true)
        panel.onEdit = { [weak self] in self?.onPracticeEdit?(turn, $0) }
        panel.onAttachment = { [weak self] in self?.onPracticeAttachment?(turn, $0, $1) }
        panel.onAction = { [weak self] in self?.onPracticeAction?(turn, $0) }
        panel.onResize = { [weak self] in
            self?.practiceLayout?.cancel()
            self?.practiceLayout = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
                self?.practiceLayout = nil
                self?.renderTranscript(scrollToEnd: false)
            }
        }
        panel.apply(state, busy: isSending)
        practicePanels[turn] = panel
        return panel
    }

    private func appendPracticeSpacer(_ view: NSView, size: NSSize, to result: NSMutableAttributedString,
                                      attributes: [NSAttributedString.Key: Any]) {
        let attachment = NSTextAttachment()
        attachment.image = NSImage(size: size)
        attachment.bounds = NSRect(x: 0, y: -4, width: size.width, height: size.height)
        let placeholder = NSMutableAttributedString(attributedString: NSAttributedString(attachment: attachment))
        placeholder.addAttributes(attributes, range: NSRange(location: 0, length: placeholder.length))
        placeholder.addAttribute(.texeedBranchMarker, value: true, range: NSRange(location: 0, length: placeholder.length))
        practicePlacements.append((result.length, view, size))
        result.append(placeholder)
    }

    private func schedulePracticeLayout() {
        guard !practicePlacements.isEmpty, practiceLayout == nil else { return }
        practiceLayout = Task { [weak self] in
            guard let self else { return }
            practiceLayout = nil
            guard let manager = transcript.layoutManager, let container = transcript.textContainer else { return }
            let origin = transcript.textContainerOrigin
            let visible = reading.documentVisibleRect.offsetBy(dx: -origin.x, dy: -origin.y).insetBy(dx: 0, dy: -180)
            let glyphs = manager.glyphRange(forBoundingRect: visible, in: container)
            let characters = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            let responder = window?.firstResponder as? NSView
            for (offset, field, size) in practicePlacements {
                if !NSLocationInRange(offset, characters), responder?.isDescendant(of: field) != true {
                    if field.superview != nil { field.removeFromSuperview() }
                    continue
                }
                manager.ensureLayout(forCharacterRange: NSRange(location: offset, length: 1))
                let glyph = manager.glyphIndexForCharacter(at: offset)
                let box = manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
                let frame = NSRect(x: box.minX + origin.x, y: box.midY + origin.y - size.height / 2,
                                   width: size.width, height: size.height)
                if field.superview !== transcript { transcript.addSubview(field) }
                if field.frame != frame { field.frame = frame }
            }
        }
    }

    private func appendAnswer(turn: String, segment: AIAnswerSegment, links: [(Int, AIBranchLink)],
                              fields: [AIPracticeField], practice: AIPracticePanel?,
                              to result: NSMutableAttributedString, attributes: [NSAttributedString.Key: Any]) {
        let source = segment.text as NSString
        let formulas = segment.presentation?.formulas ?? []
        let tables = segment.presentation?.tables ?? []
        let hidden = segment.hidden ?? []
        var hiddenIndex = 0
        var marker = 0
        var formulaIndex = 0
        var fieldIndex = 0
        var fieldOccurrences: [String: Int] = [:]
        let embedded: [(range: NSRange, field: AIPracticeField, occurrence: Int)] = fields.compactMap { field in
            let occurrence = fieldOccurrences[field.token, default: 0]
            fieldOccurrences[field.token] = occurrence + 1
            guard let start = field.start else { return nil }
            let range = NSRange(location: start, length: field.token.utf16.count)
            guard start >= 0, NSMaxRange(range) <= source.length, source.substring(with: range) == field.token else { return nil }
            return (range, field, occurrence)
        }.sorted { $0.range.location < $1.range.location }

        func appendText(_ raw: NSRange, _ style: [NSAttributedString.Key: Any]) {
            guard raw.length > 0 else { return }
            bodySpans.append(.init(turn: turn, segment: segment, range: NSRange(location: result.length, length: raw.length), source: raw))
            result.append(NSAttributedString(string: source.substring(with: raw), attributes: style))
        }

        func appendBranch(_ branch: AIBranchLink, _ style: [NSAttributedString.Key: Any]) {
            var linked = style
            linked[.link] = (branch.targetTurnId.map { "texeed-turn:" + $0 }) ?? "texeed-branch:" + branch.id
            linked[.texeedBranchMarker] = true
            result.append(NSAttributedString(string: branch.targetTurnId == nil ? " 🗨️" : " 🗨️ " + branch.title, attributes: linked))
        }

        func appendInline(_ raw: NSRange, _ style: [NSAttributedString.Key: Any], inTable: Bool = false) {
            var cursor = raw.location
            while cursor <= NSMaxRange(raw) {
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
                if hiddenOffset < min(formula?.start ?? Int.max, fieldOffset, markerOffset) {
                    appendText(NSRange(location: cursor, length: hiddenOffset - cursor), style)
                    cursor = NSMaxRange(hiddenRange)
                    while marker < links.count, links[marker].0 < cursor { marker += 1 }
                } else if markerOffset <= NSMaxRange(raw), markerOffset <= min(formula?.start ?? Int.max, fieldOffset) {
                    appendText(NSRange(location: cursor, length: markerOffset - cursor), style)
                    appendBranch(links[marker].1, style)
                    cursor = markerOffset
                    marker += 1
                } else if let candidate, fieldOffset < (formula?.start ?? Int.max),
                          let control = practice?.inlineControl(segmentId: segment.id, token: candidate.field.token,
                                                               occurrence: candidate.occurrence) {
                    appendText(NSRange(location: cursor, length: candidate.range.location - cursor), style)
                    let span = source.lineRange(for: candidate.range)
                    let ownLine = source.substring(with: span).trimmingCharacters(in: .whitespacesAndNewlines) == candidate.field.token
                    let available = max(230, reading.contentSize.width - 40)
                    let width: CGFloat = inTable ? (candidate.field.type == "textarea" ? 140 : 115) :
                        (ownLine || candidate.field.type == "textarea" ? available : 165)
                    let start = result.length
                    appendPracticeSpacer(control, size: NSSize(width: width, height: control.preferredHeight), to: result, attributes: style)
                    bodySpans.append(.init(turn: turn, segment: segment, range: NSRange(location: start, length: 1),
                                           source: candidate.range, atom: true))
                    cursor = NSMaxRange(candidate.range)
                    fieldIndex += 1
                } else if let formula {
                    appendText(NSRange(location: cursor, length: formula.start - cursor), style)
                    var renderedStyle = style
                    if formula.display, !inTable {
                        if result.length > 0, (result.string as NSString).character(at: result.length - 1) != 10,
                           (result.string as NSString).character(at: result.length - 1) != 13 {
                            result.append(NSAttributedString(string: "\n", attributes: style))
                        }
                        let paragraph = (style[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle
                            ?? NSMutableParagraphStyle()
                        paragraph.firstLineHeadIndent = 72
                        paragraph.headIndent = 72
                        paragraph.tabStops = [NSTextTab(textAlignment: .right, location: max(130, reading.contentSize.width - 38))]
                        renderedStyle[.paragraphStyle] = paragraph
                    }
                    let start = result.length
                    if let reference = formula.reference {
                        var linked = renderedStyle
                        let targetID = "\(turn)/\(segment.id)/\(formula.start)"
                        if let target = formula.target {
                            equationDestinations[targetID] = target
                            linked[.link] = "texeed-equation:" + targetID
                        }
                        linked[.font] = NSFont(name: "Times New Roman", size: 18) ?? NSFont.systemFont(ofSize: 18)
                        let title = formula.number ?? reference
                        let visible = formula.parenthesize == true ? "(" + title + ")" : title
                        result.append(NSAttributedString(string: visible, attributes: linked))
                    } else {
                        appendFormula(formula.specification, copy: source.substring(with: formula.range), to: result,
                                      attributes: renderedStyle)
                    }
                    bodySpans.append(.init(turn: turn, segment: segment, range: NSRange(location: start, length: result.length - start),
                                           source: formula.range, atom: true))
                    cursor = NSMaxRange(formula.range)
                    formulaIndex += 1
                    while marker < links.count, links[marker].0 <= cursor {
                        appendBranch(links[marker].1, renderedStyle)
                        marker += 1
                    }
                    if formula.display, let number = formula.number, formula.reference == nil {
                        var tagStyle = renderedStyle
                        tagStyle[.font] = NSFont(name: "Times New Roman", size: 18) ?? NSFont.systemFont(ofSize: 18)
                        tagStyle[.texeedBranchMarker] = true
                        result.append(NSAttributedString(string: (inTable ? " " : "\t") + "(" + number + ")", attributes: tagStyle))
                    }
                    if formula.display, !inTable, cursor < NSMaxRange(raw),
                       ![10, 13].contains(source.character(at: cursor)) {
                        result.append(NSAttributedString(string: "\n", attributes: renderedStyle))
                    }
                } else {
                    appendText(NSRange(location: cursor, length: NSMaxRange(raw) - cursor), style)
                    return
                }
            }
        }

        var cursor = 0
        for table in tables where table.start >= cursor && NSMaxRange(table.range) <= source.length && !table.rows.isEmpty {
            appendInline(NSRange(location: cursor, length: table.start - cursor), attributes)
            let columns = table.rows.map(\.count).max() ?? 0
            guard columns > 0 else { cursor = table.start; continue }
            let layout = NSTextTable()
            layout.numberOfColumns = columns
            layout.layoutAlgorithm = .automaticLayoutAlgorithm
            layout.collapsesBorders = true
            for (row, cells) in table.rows.enumerated() {
                for (column, cell) in cells.enumerated() {
                    let block = NSTextTableBlock(table: layout, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
                    block.setWidth(0.5, type: .absoluteValueType, for: .border)
                    block.setWidth(6, type: .absoluteValueType, for: .padding)
                    block.setBorderColor(palette.line)
                    if row == 0 { block.backgroundColor = palette.sidebar }
                    let style = (attributes[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle
                        ?? NSMutableParagraphStyle()
                    style.textBlocks = [block]
                    switch cell.alignment {
                    case "center": style.alignment = .center
                    case "right": style.alignment = .right
                    default: style.alignment = .left
                    }
                    var cellAttributes = attributes
                    cellAttributes[.paragraphStyle] = style
                    if row == 0 { cellAttributes[.font] = NSFont.systemFont(ofSize: 18, weight: .semibold) }
                    if cell.start >= table.start, NSMaxRange(cell.range) <= NSMaxRange(table.range) {
                        appendInline(cell.range, cellAttributes, inTable: true)
                    }
                    result.append(NSAttributedString(string: "\n", attributes: cellAttributes))
                }
            }
            cursor = NSMaxRange(table.range)
            if cursor < source.length, source.character(at: cursor) == 13 { cursor += 1 }
            if cursor < source.length, source.character(at: cursor) == 10 { cursor += 1 }
        }
        appendInline(NSRange(location: cursor, length: source.length - cursor), attributes)
    }

    private func appendFormula(_ spec: AIMathSpec, copy: String, to result: NSMutableAttributedString,
                               attributes: [NSAttributedString.Key: Any]) {
        let attachment = formulaAssets.attachment(spec, color: palette.ink)
        let text = NSMutableAttributedString(attributedString: NSAttributedString(attachment: attachment))
        let range = NSRange(location: 0, length: text.length)
        text.addAttributes(attributes, range: range)
        text.addAttribute(.texeedFormulaSource, value: copy, range: range)
        text.addAttribute(.texeedFormulaSpec, value: spec, range: range)
        result.append(text)
    }

    private func appendQuotedPreview(_ anchor: AIAnswerAnchor, to result: NSMutableAttributedString,
                                     attributes: [NSAttributedString.Key: Any]) {
        if anchor.previewKind == "formula", let tex = anchor.previewSource, !tex.isEmpty {
            appendFormula(.init(source: tex, display: anchor.previewNumber != nil || anchor.quote.hasPrefix("$$") || anchor.quote.hasPrefix("\\[")),
                          copy: anchor.quote, to: result, attributes: attributes)
            if let number = anchor.previewNumber {
                result.append(NSAttributedString(string: " (" + number + ")", attributes: attributes))
            }
        } else if let parts = anchor.previewParts, !parts.isEmpty {
            for part in parts {
                if part.kind == "formula" {
                    appendFormula(.init(source: part.text, display: part.display == true), copy: part.copyTex ?? part.text,
                                  to: result, attributes: attributes)
                } else { result.append(NSAttributedString(string: part.text, attributes: attributes)) }
            }
        } else {
            result.append(NSAttributedString(string: anchor.quote, attributes: attributes))
        }
    }

    @objc private func updateVisibleFormulas() {
        schedulePracticeLayout()
        formulaRun?.cancel()
        formulaRun = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(35)) } catch { return }
            guard let self, let manager = transcript.layoutManager, let container = transcript.textContainer,
                  let storage = transcript.textStorage, storage.length > 0 else { return }
            let visible = reading.documentVisibleRect.insetBy(dx: 0, dy: -260)
            let glyphs = manager.glyphRange(forBoundingRect: visible, in: container)
            let range = NSIntersectionRange(manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil),
                                            NSRange(location: 0, length: storage.length))
            var specs: [AIMathSpec] = []
            storage.enumerateAttribute(.texeedFormulaSpec, in: range) { value, _, _ in
                if let spec = value as? AIMathSpec { specs.append(spec) }
            }
            formulaAssets.request(specs)
        }
    }

    private func refreshFormulaAttachments(_ specs: Set<AIMathSpec>) {
        guard let storage = transcript.textStorage, storage.length > 0, let manager = transcript.layoutManager else { return }
        var changed: [(NSRange, AIMathSpec)] = []
        storage.enumerateAttribute(.texeedFormulaSpec, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if let key = value as? AIMathSpec, specs.contains(key) { changed.append((range, key)) }
        }
        guard !changed.isEmpty else { return }
        let origin = reading.contentView.bounds.origin
        guard let container = transcript.textContainer, manager.numberOfGlyphs > 0 else { return }
        let visibleGlyph = min(manager.glyphIndex(for: origin, in: container), manager.numberOfGlyphs - 1)
        let character = manager.characterIndexForGlyph(at: visibleGlyph)
        let offset = manager.lineFragmentRect(forGlyphAt: visibleGlyph, effectiveRange: nil).minY
        storage.beginEditing()
        for (range, spec) in changed {
            storage.addAttribute(.attachment, value: formulaAssets.attachment(spec, color: palette.ink), range: range)
        }
        storage.endEditing()
        if character < storage.length, reading.contentView.bounds.origin == origin,
           manager.numberOfGlyphs > 0 {
            manager.ensureLayout(forCharacterRange: NSRange(location: character, length: 1))
            let nextGlyph = manager.glyphIndexForCharacter(at: character)
            let newOffset = manager.lineFragmentRect(forGlyphAt: nextGlyph, effectiveRange: nil).minY
            if newOffset != offset {
                reading.contentView.scroll(to: NSPoint(x: origin.x, y: max(0, origin.y + newOffset - offset)))
                reading.reflectScrolledClipView(reading.contentView)
            }
        }
    }

    private func anchorRange(_ anchor: AIAnswerAnchor, in segment: AIAnswerSegment) -> NSRange? {
        let source = segment.text as NSString
        let known = NSRange(location: max(0, anchor.offset), length: max(0, anchor.length))
        if anchor.revision == segment.revision, known.length > 0, NSMaxRange(known) <= source.length { return known }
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

    func reveal(_ anchor: AIAnswerAnchor, owner: String? = nil) {
        let spans = bodySpans.filter { $0.turn == anchor.turnId }
        for segment in spans.map(\.segment) where segment.id == anchor.segmentId || owner.flatMap({ segment.linkOffsets?[$0] }) != nil {
            let sourcePoint = owner.flatMap { segment.linkOffsets?[$0] }
            var resolved = anchorRange(anchor, in: segment)
            if anchor.previewKind == "formula", resolved == nil {
                let formulas = segment.presentation?.formulas.filter { $0.reference == nil } ?? []
                let identical = formulas.filter { $0.source == anchor.previewSource }
                let numbered = formulas.filter { $0.number != nil && $0.number == anchor.previewNumber }
                resolved = identical.count == 1 ? identical[0].range : numbered.count == 1 ? numbered[0].range : nil
                if resolved == nil, let sourcePoint {
                    resolved = formulas.first(where: { $0.start < sourcePoint && NSMaxRange($0.range) >= sourcePoint })?.range
                }
            }
            if let resolved, let displayed = visibleAnswerRange(turn: anchor.turnId, segment: segment.id, source: resolved) {
                revealReadingRange(displayed)
                return
            }
            if let sourcePoint, let span = spans.last(where: { $0.segment.id == segment.id && $0.source.location <= sourcePoint }),
               sourcePoint <= NSMaxRange(span.source) {
                let at = span.atom ? NSMaxRange(span.range) : span.range.location + sourcePoint - span.source.location
                revealReadingRange(NSRange(location: at, length: 0))
                return
            }
        }
        showNotice("无法定位引用出处，原回答可能已改变。")
    }

    private func visibleAnswerRange(turn: String, segment: String, source: NSRange) -> NSRange? {
        var display: NSRange?
        for span in bodySpans where span.turn == turn && span.segment.id == segment {
            let piece = NSIntersectionRange(span.source, source)
            if piece.length > 0 {
                let visible = span.visibleRange(piece)
                display = display.map { NSUnionRange($0, visible) } ?? visible
            }
        }
        return display
    }

    private func revealReadingRange(_ range: NSRange) {
        transcript.setSelectedRange(range)
        transcript.scrollRangeToVisible(range)
        let rectangle = transcript.firstRect(forCharacterRange: range, actualRange: nil)
        if let window, !rectangle.isEmpty {
            let local = transcript.convert(window.convertFromScreen(rectangle), from: nil)
            let y = max(0, min(local.midY - reading.contentSize.height / 2, transcript.bounds.height - reading.contentSize.height))
            reading.contentView.scroll(to: NSPoint(x: 0, y: y))
            reading.reflectScrolledClipView(reading.contentView)
        }
        window?.makeFirstResponder(transcript)
    }

    private func readSelection() -> AIAnswerSelection? {
        let selection = transcript.selectedRange()
        guard selection.length > 0 else { return nil }
        let touched = bodySpans.filter { NSIntersectionRange($0.range, selection).length > 0 }
        guard let first = touched.first, touched.allSatisfy({ $0.turn == first.turn && $0.segment.id == first.segment.id }) else { return nil }
        let offsets = touched.map { span -> NSRange in
            let visible = NSIntersectionRange(span.range, selection)
            return span.rawRange(visible)
        }
        guard let low = offsets.map(\.location).min(), let high = offsets.map(NSMaxRange).max(), high > low else { return nil }
        let raw = (first.segment.text as NSString).substring(with: NSRange(location: low, length: high - low))
        return AIAnswerSelection(turnId: first.turn, segmentId: first.segment.id, offset: low, length: high - low, quote: raw, revision: first.segment.revision)
    }

    private func answerMenu(_ event: NSEvent) -> NSMenu? {
        let localPoint = transcript.convert(event.locationInWindow, from: nil)
        let offset = transcript.characterIndexForInsertion(at: localPoint)
        if let atom = transcript.formula(at: localPoint),
           !NSLocationInRange(atom, transcript.selectedRange()) {
            transcript.setSelectedRange(NSRange(location: atom, length: 1))
        }
        let selection = readSelection()
        let turnId = selection?.turnId ?? answerSpans.first { NSLocationInRange(offset, $0.range) }?.id
        guard let turnId, current?.turns.first(where: { $0.id == turnId })?.incomplete == false else { return nil }
        turnMenuAnchor = offset
        let menu = NSMenu()
        if transcript.annotationMarking {
            addMenuItem(menu, "结束回答批注", #selector(stopAnswerAnnotation), target: self)
            menu.addItem(.separator())
        } else if selection == nil {
            addMenuItem(menu, "进入回答批注模式", #selector(startAnswerAnnotation), target: self)
            menu.addItem(.separator())
        }
        if selection != nil {
            addMenuItem(menu, "复制", #selector(NSText.copy(_:)), target: transcript)
            addMenuItem(menu, "批注到当前会话", #selector(annotateAnswer), target: self)
            addMenuItem(menu, "从所选内容追问", #selector(followUpAnswer), target: self)
            menu.addItem(.separator())
        }
        addMenuItem(menu, "整理这一段", #selector(editAnswer(_:)), target: self, value: turnId)
        addMenuItem(menu, "请 AI 改这一轮", #selector(reviseAnswer(_:)), target: self, value: turnId)
        if current?.turns.first(where: { $0.id == turnId })?.hasRevisions == true {
            addMenuItem(menu, "编辑历史", #selector(revisionHistory(_:)), target: self, value: turnId)
        }
        return menu
    }

    private func addMenuItem(_ menu: NSMenu, _ title: String, _ action: Selector,
                             target: AnyObject, value: String? = nil) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = target
        item.representedObject = value
        menu.addItem(item)
    }

    func beginAnnotation() {
        guard current != nil, revisionSurface == nil,
              current?.turns.contains(where: { !$0.incomplete && !$0.segments.isEmpty }) == true else { return }
        transcript.annotationMarking = true
        onAnnotationModeChanged?()
        window?.makeFirstResponder(transcript)
        showNotice("拖动选择回答中的文字，按 Esc 退出批注模式。")
    }

    func cancelAnnotation() {
        guard transcript.annotationMarking else { return }
        transcript.annotationMarking = false
        if status.stringValue == "拖动选择回答中的文字，按 Esc 退出批注模式。" {
            showNotice("")
        }
    }

    @objc private func startAnswerAnnotation() { beginAnnotation() }
    @objc private func stopAnswerAnnotation() { cancelAnnotation() }

    @objc private func annotateAnswer() {
        guard let selection = readSelection() else { return }
        let screen = transcript.firstRect(forCharacterRange: transcript.selectedRange(), actualRange: nil)
        let position = window.map { convert($0.convertFromScreen(screen), from: nil) } ?? bounds
        onAnswerAnnotation?(selection, position)
    }

    @objc private func followUpAnswer() { if let selected = readSelection() { onFollowUp?(selected) } }

    @objc private func editAnswer(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        let hint = bodySpans.first { $0.turn == id && NSLocationInRange(turnMenuAnchor, $0.range) }.map { span in
            let local = min((span.segment.text as NSString).length, max(0, turnMenuAnchor - span.range.location + span.source.location))
            let source = span.segment.text as NSString
            let line = source.lineRange(for: NSRange(location: local, length: 0))
            return source.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        onEditAnswer?(id, hint)
    }

    @objc private func reviseAnswer(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { onAIRevise?(id) }
    }

    @objc private func revisionHistory(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { onRevisionHistory?(id) }
    }

    private func showAttachmentMenu() {
        let menu = NSMenu()
        addMenuItem(menu, "上传文件…", #selector(chooseAttachment(_:)), target: self, value: "upload")
        addMenuItem(menu, "引用文件…", #selector(chooseAttachment(_:)), target: self, value: "reference")
        addMenuItem(menu, "引用文件夹…", #selector(chooseAttachment(_:)), target: self, value: "directory")
        menu.popUp(positioning: nil, at: .zero, in: addAttachment)
    }

    @objc private func chooseAttachment(_ sender: NSMenuItem) {
        if let action = sender.representedObject as? String { onAddAttachment?(action) }
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard textView === transcript, let key = link as? String else { return false }
        if key == "texeed-origin" { onBranchOrigin?(); return true }
        if key.hasPrefix("texeed-equation:"),
           let target = equationDestinations[String(key.dropFirst("texeed-equation:".count))] {
            openEquation(target, from: charIndex, jump: (NSApp.currentEvent?.clickCount ?? 0) > 1)
            return true
        }
        if key.hasPrefix("texeed-retry:") { onRetry?(String(key.dropFirst("texeed-retry:".count))); return true }
        if key.hasPrefix("texeed-turn:") {
            let id = String(key.dropFirst("texeed-turn:".count))
            if let turn = answerSpans.first(where: { $0.id == id }) {
                revealReadingRange(NSRange(location: turn.range.location, length: 0))
            }
            return true
        }
        if key.hasPrefix("texeed-branch:") { onSelect?(String(key.dropFirst("texeed-branch:".count))); return true }
        if key.hasPrefix("texeed-reference:"),
           let reference = visibleReferences[String(key.dropFirst("texeed-reference:".count))] {
            onOpenReference?(reference)
            return true
        }
        return false
    }

    func previewFormula(_ anchor: AIAnswerAnchor, ready: @escaping (NSImage?) -> Void) {
        guard anchor.previewKind == "formula", let source = anchor.previewSource else { ready(nil); return }
        let display = anchor.previewNumber != nil || anchor.quote.hasPrefix("$$") || anchor.quote.hasPrefix("\\[")
        let spec = AIMathSpec(source: source, display: display)
        formulaAssets.preview(spec) { [weak self] image in
            guard let self, image != nil else { ready(nil); return }
            ready(formulaAssets.attachment(spec, color: palette.ink, maximumWidth: 340).image)
        }
    }

    private func openEquation(_ target: AIFormulaTarget, from character: Int, jump: Bool) {
        let source = NSRange(location: target.offset, length: target.length)
        guard let range = visibleAnswerRange(turn: target.turnId, segment: target.segmentId, source: source),
              let formula = current?.turns.first(where: { $0.id == target.turnId })?.segments.first(where: { $0.id == target.segmentId })?
                .presentation?.formulas.first(where: { $0.start == target.offset }) else { return }
        if jump {
            equationPopover.close()
            revealReadingRange(range)
            return
        }
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 108))
        let image = NSImageView()
        image.image = formulaAssets.attachment(formula.specification, color: palette.ink, maximumWidth: 320).image
        equationImage = image
        formulaAssets.preview(formula.specification) { [weak self, weak image] loaded in
            guard let self, let image, equationImage === image, loaded != nil else { return }
            image.image = formulaAssets.attachment(formula.specification, color: palette.ink, maximumWidth: 320).image
        }
        image.imageScaling = .scaleProportionallyDown
        image.setAccessibilityLabel(formula.copyTex)
        let number = NSTextField(labelWithString: formula.number.map { "(" + $0 + ")" } ?? "")
        number.font = NSFont(name: "Times New Roman", size: 18)
        let line = NSStackView(views: [image, number])
        line.orientation = .horizontal
        line.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        addPinned(line, to: box)
        let controller = NSViewController()
        controller.view = box
        equationPopover.contentViewController = controller
        let screen = transcript.firstRect(forCharacterRange: NSRange(location: character, length: 1), actualRange: nil)
        if let window, !screen.isEmpty {
            equationPopover.show(relativeTo: transcript.convert(window.convertFromScreen(screen), from: nil), of: transcript, preferredEdge: .maxY)
        }
    }

    func showNotice(_ message: String) { status.stringValue = message }
    func focusComposer() { window?.makeFirstResponder(composer) }

    @objc private func selectConversation() {
        let index = conversationMenu.indexOfSelectedItem
        if displayedIDs.indices.contains(index) { onSelect?(displayedIDs[index]) }
    }

    func textDidChange(_ notification: Notification) {
        guard notification.object as? NSTextView === composer, !loadingDraft else { return }
        refreshSend()
        onDraft?(composer.string)
        refreshMentions()
    }

    func setMentionRoot(_ root: String?) {
        guard root != mentionRoot else { return }
        mentionScan?.cancel()
        mentionScan = nil
        mentionLookup?.cancel()
        mentionContents = nil
        mentionRoot = root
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
              let root = mentionRoot, let (_, query) = mentionQuery else { mentions.dismiss(); return }
        if let catalog = mentionContents {
            showMentions(catalog, matching: query)
            return
        }
        if mentionScan == nil { mentionScan = Task.detached(priority: .utility) { AIMentionCandidate.list(root: root) } }
        let scan = mentionScan
        mentionLookup = Task { [weak self] in
            guard let catalog = await scan?.value, let self, !Task.isCancelled, mentionRoot == root else { return }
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
        composer.insertText(candidate.token + " ", replacementRange: range)
        loadingDraft = false
        refreshSend()
        onMention?(.init(kind: "reference", path: candidate.path, mentionToken: candidate.token),
                   previous, composer.string)
        focusComposer()
    }

    func restoreDraft(_ prior: String, ifMatching expected: String) {
        guard composer.string == expected else { return }
        loadingDraft = true
        composer.string = prior
        composer.setSelectedRange(NSRange(location: (prior as NSString).length, length: 0))
        loadingDraft = false
        refreshSend()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard notification.object as? NSTextView === composer, !loadingDraft else { return }
        refreshMentions()
    }

    private func refreshSend() {
        sendButton.isEnabled = current != nil &&
            (!composer.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
             current?.references.contains { $0.selected && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } == true ||
             current?.turns.contains { $0.form?.canSubmit == true } == true)
    }

    private func send() {
        guard !sendButton.isHidden, sendButton.isEnabled else { return }
        onSend?(composer.string)
    }
}

private extension NSAttributedString.Key {
    static let texeedBranchMarker = Self("TeXeed.AIBranchMarker")
}

@MainActor private final class AIReadingTextView: NSTextView {
    var contextMenu: ((NSEvent) -> NSMenu?)?
    var annotationSelected: (() -> Void)?
    var annotationCancelled: (() -> Void)?
    var onLayout: (() -> Void)?

    override func layout() {
        super.layout()
        onLayout?()
    }
    var annotationMarking = false {
        didSet { window?.invalidateCursorRects(for: self) }
    }

    override func menu(for event: NSEvent) -> NSMenu? { contextMenu?(event) ?? super.menu(for: event) }

    override func resetCursorRects() {
        super.resetCursorRects()
        if annotationMarking { addCursorRect(visibleRect, cursor: .crosshair) }
    }

    override func keyDown(with event: NSEvent) {
        if annotationMarking, event.keyCode == 53 { annotationCancelled?(); return }
        super.keyDown(with: event)
    }

    func formula(at localPoint: NSPoint) -> Int? {
        guard let layoutManager, let textContainer, let storage = textStorage, storage.length > 0 else { return nil }
        let origin = textContainerOrigin
        let point = NSPoint(x: localPoint.x - origin.x, y: localPoint.y - origin.y)
        let glyph = layoutManager.glyphIndex(for: point, in: textContainer)
        guard glyph < layoutManager.numberOfGlyphs else { return nil }
        let bounds = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer)
        guard bounds.contains(point) else { return nil }
        let character = layoutManager.characterIndexForGlyph(at: glyph)
        return character < storage.length && storage.attribute(.texeedFormulaSource, at: character, effectiveRange: nil) != nil ? character : nil
    }

    override func mouseDown(with event: NSEvent) {
        if annotationMarking, let atom = formula(at: convert(event.locationInWindow, from: nil)) {
            setSelectedRange(NSRange(location: atom, length: 1))
            annotationSelected?()
            return
        }
        super.mouseDown(with: event)
        if annotationMarking, selectedRange().length > 0 { annotationSelected?() }
    }

    override func copy(_ sender: Any?) {
        guard let storage = textStorage, selectedRange().length > 0 else { super.copy(sender); return }
        let source = storage.attributedSubstring(from: selectedRange())
        var output = ""
        var customized = false
        let characters = source.string as NSString
        source.enumerateAttributes(in: NSRange(location: 0, length: source.length)) { values, range, _ in
            if values[.texeedBranchMarker] != nil { customized = true }
            else if let formula = values[.texeedFormulaSource] as? String { customized = true; output += formula }
            else { output += characters.substring(with: range) }
        }
        guard customized else { super.copy(sender); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(output, forType: .string)

    }
}

@MainActor private final class AIComposer: NSTextView {
    var submit: (() -> Void)?
    var addAttachments: (([AIAttachmentInput]) -> Void)?
    var mentionKey: ((NSEvent) -> Bool)?
    var endMentions: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if !hasMarkedText(), mentionKey?(event) == true { return }
        super.keyDown(with: event)
    }

    override func resignFirstResponder() -> Bool {
        endMentions?()
        return super.resignFirstResponder()
    }

    override func paste(_ sender: Any?) {
        let inputs = Self.inputs(from: NSPasteboard.general)
        if inputs.isEmpty { super.paste(sender) }
        else { addAttachments?(inputs) }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let board = sender.draggingPasteboard
        return board.availableType(from: [.fileURL, .png, .tiff]) != nil ? .copy : super.draggingEntered(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let items = Self.inputs(from: sender.draggingPasteboard)
        guard !items.isEmpty else { return super.performDragOperation(sender) }
        addAttachments?(items)
        return true
    }

    private static func inputs(from board: NSPasteboard) -> [AIAttachmentInput] {
        if let paths = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !paths.isEmpty {
            return paths.map { url in
                let folder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                return .init(kind: folder ? "reference" : "upload", path: url.path)
            }
        }
        if let png = aiPNG(from: board) { return [.init(kind: "image", mimeType: "image/png", base64: png.base64EncodedString())] }
        return []
    }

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


@MainActor func aiPNG(from board: NSPasteboard) -> Data? {
    if let data = board.data(forType: .png) { return data }
    if let data = board.data(forType: .tiff),
       let bitmap = NSBitmapImageRep(data: data) { return bitmap.representation(using: .png, properties: [:]) }
    return nil
}
