import AppKit

@MainActor final class AISettingsView: NSView {
    private enum Page: Equatable { case connections, connectionTypes, editor }
    private struct ConnectionDraft {
        let name: String
        let address: String
        let secret: String
        let executablePath: String?
    }

    private let scroll = NSScrollView()
    private let document = AISettingsDocument()
    private let content = NSStackView()
    private var formWidth: NSLayoutConstraint!
    private let status = NSTextField(wrappingLabelWithString: "")
    private let name = NSTextField()
    private let address = NSTextField()
    private lazy var executablePath: NSTextField = {
        let path = NSTextField()
        path.setAccessibilityIdentifier("TeXeed.AISettings.AgyExecutable")
        path.setAccessibilityLabel("agy 可执行文件路径（可选）")
        path.placeholderString = "留空自动查找 agy"
        return path
    }()
    private let secret = NSSecureTextField()
    private let clearSecret = NSButton(checkboxWithTitle: "清除已保存的网关密钥", target: nil, action: nil)
    private let accountLabel = NSTextField(wrappingLabelWithString: "")
    private let model = NSComboBox()
    private let effort = NSPopUpButton()
    private let modelDirectory: AIComposerModelDirectory
    private let openAuthorization: (URL) -> Bool
    private weak var newConnectionButton: NSButton?
    private var profiles = AIProfiles(profiles: [], activeProfileId: nil) {
        didSet {
            if profiles.active != oldValue.active { modelDirectory.profileChanged(profiles.active, credentialsChanged: false) }
        }
    }
    private var page: Page = .connections
    private var operation: Task<Void, Never>?
    private var retiringOperation: Task<Void, Never>?
    private var operationId = UUID()
    private var editorId: String?
    private var editorKind = ""
    private var selectedConnection: AIProfile? { profiles.profiles.first { $0.id == editorId } }
    private var modelOptions: [AIModelChoice] = []
    private var modelDefaults: (model: String, effort: String)?
    private var modelPresentation: Task<Void, Never>?
    private var wizardDraft: [String: ConnectionDraft] = [:]
    private weak var authorizationButton: NSButton?
    private var authorizationTitle: String?

    init(modelDirectory: AIComposerModelDirectory, openAuthorization: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        self.modelDirectory = modelDirectory
        self.openAuthorization = openAuthorization
        super.init(frame: .zero)
        setAccessibilityIdentifier("TeXeed.AISettings")
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        addPinned(scroll, to: self)
        scroll.documentView = document
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 12
        document.addSubview(content)
        content.translatesAutoresizingMaskIntoConstraints = false
        formWidth = content.widthAnchor.constraint(equalToConstant: 300)
        formWidth.isActive = true
        status.textColor = .secondaryLabelColor
        status.setAccessibilityIdentifier("TeXeed.AISettings.Status")
        name.setAccessibilityIdentifier("TeXeed.AISettings.ConnectionName")
        name.setAccessibilityLabel("连接名称")
        address.setAccessibilityLabel("服务地址")
        secret.setAccessibilityLabel("密钥")
        model.setAccessibilityLabel("默认模型")
        effort.setAccessibilityLabel("推理强度")
        model.target = self
        model.action = #selector(selectedModelChanged)
        clearSecret.target = self
        clearSecret.action = #selector(clearSecretChanged)
        showConnections()
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let viewport = scroll.contentSize
        guard viewport.width > 36 else { return }
        let width = min(640, viewport.width - 36)
        if formWidth.constant != width { formWidth.constant = width }
        let height = ceil(content.fittingSize.height)
        let size = NSSize(width: viewport.width, height: max(viewport.height, height + 36))
        if document.frame.size != size { document.setFrameSize(size) }
        let frame = NSRect(x: (size.width - width) / 2, y: 18, width: width, height: height)
        if content.frame != frame { content.frame = frame }
    }

    func open() {
        guard page == .connections, operation == nil else { return }
        run { [self] in
            let loaded: AIProfiles = try await Bridge.required(BridgeRequest("aiProfiles"))
            try Task.checkCancellation()
            profiles = loaded
            if page == .connections {
                showConnections(status.stringValue)
                loadActiveModels()
            }
        }
    }

    @discardableResult
    func close() -> Task<Void, Never>? {
        cancelOperation()
        modelPresentation?.cancel()
        showConnections()
        return retiringOperation
    }

    private func startPage(_ next: Page, title: String) {
        page = next
        authorizationButton = nil
        modelDefaults = nil
        content.arrangedSubviews.forEach { content.removeArrangedSubview($0); $0.removeFromSuperview() }
        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 22, weight: .semibold)
        add(heading)
        status.stringValue = ""
        scroll.contentView.scroll(to: .zero)
    }

    private func add(_ view: NSView, fill: Bool = false) {
        content.addArrangedSubview(view)
        if fill { view.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true }
        needsLayout = true
    }

    private func button(_ title: String, _ action: @escaping () -> Void) -> NSButton {
        let button = ActionButton(title, fire: action)
        button.isBordered = true
        button.bezelStyle = .rounded
        return button
    }

    private func row(_ controls: [NSView]) -> NSStackView {
        let stack = NSStackView(views: controls)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        return stack
    }

    private func showConnections(_ message: String = "", focusNewConnection: Bool = false) {
        let restoreFocus = focusNewConnection || newConnectionButton.map { window?.firstResponder === $0 } == true
        editorId = nil
        editorKind = ""
        wizardDraft.removeAll()
        startPage(.connections, title: "AI 设置")
        let newConnection = button("新建连接向导") { [weak self] in self?.showConnectionTypes() }
        newConnectionButton = newConnection
        add(newConnection)
        for profile in profiles.profiles {
            let active = profiles.activeProfileId == profile.id
            let title = NSTextField(labelWithString: profile.name)
            title.lineBreakMode = .byTruncatingTail
            title.toolTip = profile.name
            let provider = NSTextField(labelWithString: providerName(profile.kind))
            provider.font = .systemFont(ofSize: 12)
            provider.textColor = .secondaryLabelColor
            let labels = NSStackView(views: [title, provider])
            labels.orientation = .vertical
            labels.alignment = .leading
            labels.spacing = 2
            labels.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let switchLabel = (active ? "停用「" : "激活「") + profile.name + "」"
            let toggle = AIConnectionSwitch(title: switchLabel, enabled: active) { [weak self] in
                self?.changeActive(profile, activate: !active)
            }
            let remove = AIConnectionDeleteButton("删除", fire: {})
            remove.isBordered = true
            remove.bezelStyle = .rounded
            remove.fire = { [weak self, weak remove] in
                if let remove { _ = remove.window?.makeFirstResponder(remove) }
                self?.confirmDelete(profile)
            }
            let actions = row([toggle, labels, NSView(),
                               button("编辑") { [weak self] in self?.showEditor(profile.kind, profile) }, remove])
            add(actions, fill: true)
            let divider = NSBox()
            divider.boxType = .separator
            add(divider, fill: true)
        }
        if profiles.profiles.isEmpty { add(NSTextField(labelWithString: "尚未添加连接。")) }
        add(status, fill: true)
        status.stringValue = message
        if restoreFocus { window?.makeFirstResponder(newConnection) }
    }

    private func showConnectionTypes() {
        startPage(.connectionTypes, title: "新建连接向导")
        add(NSTextField(labelWithString: "选择连接类型"))
        let oauth = button("ChatGPT OAuth") { [weak self] in self?.showEditor("chatgpt", nil) }
        add(oauth)
        add(button("Magpie") { [weak self] in self?.showEditor("magpie", nil) })
        add(button(providerName("agy")) { [weak self] in self?.showEditor("agy", nil) })
        add(button("返回连接列表") { [weak self] in self?.showConnections(focusNewConnection: true) })
        window?.makeFirstResponder(oauth)
    }

    private func showEditor(_ kind: String, _ profile: AIProfile?) {
        cancelOperation()
        editorId = profile?.id
        editorKind = kind
        let creating = profile == nil
        let draft = creating ? wizardDraft[kind] : nil
        startPage(.editor, title: creating ? "新建连接" : "编辑连接")
        add(NSTextField(labelWithString: providerName(kind)))
        name.stringValue = draft?.name ?? profile?.name ?? ""
        add(NSTextField(labelWithString: "连接名称"))
        add(name, fill: true)
        if kind == "chatgpt" {
            let account = profile.flatMap { try? AIOAuth.account(for: $0) }
            accountLabel.stringValue = creating ? "在系统浏览器中选择 ChatGPT 账号和工作区。" : accountText(account)
            add(accountLabel, fill: true)
            if let profile {
                let signIn = button(account == nil ? "登录 ChatGPT" : "重新授权") { [weak self] in self?.authorize(profile) }
                authorizationButton = signIn
                let signOut = button("退出登录") { [weak self] in self?.logout(profile) }
                signOut.isEnabled = account != nil
                add(row([signIn, signOut]))
            }
        } else if kind == "agy" {
            let instruction = NSTextField(wrappingLabelWithString:
                "请先在终端运行 agy acp --login。TeXeed 使用该 CLI 已登录的 Google 账号，不保存登录凭据。")
            instruction.isSelectable = true
            add(instruction, fill: true)
            add(NSTextField(labelWithString: "agy 可执行文件路径（可选）"))
            executablePath.stringValue = draft?.executablePath ?? profile?.executablePath ?? ""
            add(executablePath, fill: true)
            add(NSTextField(wrappingLabelWithString:
                "支持文字对话及文字引文；暂不支持附件或截图，也不能操作项目文件、写回改稿或运行编译。"), fill: true)
            add(button("检查连接") { [weak self] in self?.checkAgy() })
        } else {
            address.stringValue = draft?.address ?? profile?.baseUrl ?? "http://127.0.0.1:3425/v1"
            add(NSTextField(labelWithString: "服务地址"))
            add(address, fill: true)
            add(NSTextField(labelWithString: kind == "magpie" ? "网关密钥（可选）" : "替换 API Key"))
            secret.stringValue = draft?.secret ?? ""
            secret.isEnabled = true
            add(secret, fill: true)
            if kind == "magpie", let profile, (try? AIKeychain.read(profile: profile)) != nil {
                clearSecret.state = .off
                add(clearSecret)
            }
        }
        if let profile, profiles.activeProfileId == profile.id {
            modelOptions = []
            modelDefaults = (profile.model, profile.reasoningEffort)
            model.removeAllItems()
            model.stringValue = profile.model
            add(NSTextField(labelWithString: "默认模型"))
            model.setContentHuggingPriority(.defaultLow, for: .horizontal)
            add(row([model, button("刷新模型") { [weak self] in self?.loadActiveModels(refresh: true) }]), fill: true)
            setEfforts(profile.reasoningEffort)
            add(row([NSTextField(labelWithString: "推理强度"), effort]))
        }
        let save = button(creating && kind == "chatgpt" ? "登录并保存" : "保存") { [weak self] in self?.saveConnection() }
        if creating && kind == "chatgpt" { authorizationButton = save }
        add(row([save, button(creating ? "上一步" : "取消") { [weak self] in self?.backFromEditor() }]))
        add(status, fill: true)
        window?.makeFirstResponder(name)
        if modelDefaults != nil { loadActiveModels() }
    }

    private func providerName(_ kind: String) -> String {
        switch kind {
        case "chatgpt": "ChatGPT OAuth"
        case "magpie": "Magpie"
        case "agy": "Antigravity CLI (agy)"
        default: "Responses API"
        }
    }

    private func accountText(_ account: AIOAuthAccount?) -> String {
        guard let account else { return "尚未登录 ChatGPT。" }
        return account.email.isEmpty ? "已登录 ChatGPT。" : "已登录 " + account.email
    }

    private func backFromEditor() {
        cancelOperation()
        guard editorId == nil else { showConnections(); return }
        wizardDraft[editorKind] = ConnectionDraft(name: name.stringValue, address: address.stringValue,
            secret: secret.stringValue, executablePath: editorKind == "agy" ? agyPathInput() : nil)
        showConnectionTypes()
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        cancelOperation()
        let id = operationId
        let previous = retiringOperation
        operation = Task { [weak self] in
            // The previous authorization owns the loopback listener until its process exits.
            await previous?.value
            guard let self, operationId == id, !Task.isCancelled else { return }
            retiringOperation = nil
            defer { if operationId == id { operation = nil } }
            do { try await action() }
            catch where !Task.isCancelled && operationId == id { status.stringValue = error.localizedDescription }
            catch {}
        }
    }

    private func cancelOperation() {
        operationId = UUID()
        if let operation {
            operation.cancel()
            retiringOperation = operation
            self.operation = nil
        }
        if authorizationTitle != nil {
            restoreAuthorizationButton()
            status.stringValue = ""
        }
    }

    private func commitConnection<Value>(_ write: @escaping @MainActor () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        // Keep the configuration and Keychain steps together once a write starts.
        let saved = try await Task { try await write() }.value
        try Task.checkCancellation()
        return saved
    }

    private func changeActive(_ profile: AIProfile, activate: Bool) {
        guard page == .connections else { return }
        run { [self] in
            if activate && profile.kind == "chatgpt" {
                guard let account = try AIOAuth.account(for: profile), !account.accessToken.isEmpty else {
                    status.stringValue = "该连接尚未配置完成或已被删除。"
                    return
                }
            }
            var request = BridgeRequest("aiActivate")
            request.profileId = profile.id
            request.activateProfile = activate
            if activate && profile.kind == "agy" { status.stringValue = "正在检查 Antigravity CLI…" }
            let saved: AIProfiles = try await Bridge.required(request)
            try Task.checkCancellation()
            profiles = saved
            if page == .connections {
                showConnections((activate ? "已激活「" : "已停用「") + profile.name + "」。")
                loadActiveModels()
            }
        }
    }

    private func confirmDelete(_ profile: AIProfile) {
        guard let window else { return }
        let provider = providerName(profile.kind)
        let account = profile.kind == "chatgpt" ? (try? AIOAuth.account(for: profile))?.email : nil
        let description = account.flatMap { $0.isEmpty ? nil : provider + " · " + $0 } ?? provider
        let detail = profile.kind == "agy"
            ? "仅移除 TeXeed 的连接配置，不会退出 Antigravity CLI 登录。"
            : "将移除本机保存的连接配置与凭据。"
        AIFixedPrompt.deleteConnection(name: profile.name, provider: description, detail: detail, over: window) { [weak self] in
            self?.delete(profile)
        }
    }

    private func delete(_ profile: AIProfile) {
        run { [self] in
            let saved = try await commitConnection {
                var request = BridgeRequest("aiDeleteProfile")
                request.profileId = profile.id
                let value: AIProfiles = try await Bridge.required(request)
                if profile.kind == "chatgpt" { try AIOAuth.unlink(profile) }
                else if profile.kind != "agy" { try AIKeychain.remove(profile: profile) }
                return value
            }
            profiles = saved
            if page == .connections { showConnections("已删除「\(profile.name)」。") }
        }
    }

    private func saveConnection() {
        let previous = selectedConnection
        let creatingOAuth = editorKind == "chatgpt" && previous == nil
        if creatingOAuth && authorizationTitle != nil {
            cancelAuthorization()
            return
        }
        let title = name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 200 else {
            status.stringValue = "请填写 1–200 字的连接名称。"
            window?.makeFirstResponder(name)
            return
        }
        let editedDefaults = previous?.id != nil && previous?.id == profiles.activeProfileId
        let endpoint = editorKind == "chatgpt" ? AIOAuth.endpoint
            : editorKind == "agy" ? "" : address.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let profile = AIProfile(id: previous?.id ?? UUID().uuidString, name: title, baseUrl: endpoint,
                                model: editedDefaults ? model.stringValue : previous?.model ?? "",
                                reasoningEffort: editedDefaults ? (effort.selectedItem?.representedObject as? String ?? "") : previous?.reasoningEffort ?? "",
                                kind: editorKind, executablePath: editorKind == "agy" ? currentAgyPath() : nil)
        let token = editorKind == "agy" ? "" : secret.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let removeSecret = clearSecret.superview != nil && clearSecret.state == .on
        run { [self] in
            let account = creatingOAuth ? try await signIn(initialLabel: "登录并保存", prior: nil) : nil
            let saved = try await commitConnection {
                var request = BridgeRequest("aiConfigure")
                request.aiProfile = profile
                request.activateProfile = false
                let value: AIProfiles = try await Bridge.required(request)
                let normalized = value.profiles.first { $0.id == profile.id } ?? profile
                if let account { try AIOAuth.store(account, for: normalized) }
                else if normalized.kind != "chatgpt" && normalized.kind != "agy" {
                    if removeSecret { try AIKeychain.remove(profile: normalized) }
                    else if !token.isEmpty { try AIKeychain.write(token, profile: normalized) }
                }
                return value
            }
            let activeUnchanged = saved.active == profiles.active
            profiles = saved
            if activeUnchanged, saved.activeProfileId == profile.id, removeSecret || !token.isEmpty {
                modelDirectory.profileChanged(saved.active, credentialsChanged: true)
            }
            showConnections(previous == nil ? "已添加「\(title)」。可在列表中激活。" : "已保存「\(title)」。")
        }
    }

    private func agyPathInput() -> String {
        executablePath.currentEditor()?.string ?? executablePath.stringValue
    }

    private func currentAgyPath() -> String? {
        let path = agyPathInput().trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : path
    }

    private func checkAgy() {
        guard page == .editor, editorKind == "agy" else { return }
        let path = currentAgyPath()
        let profile = AIProfile(id: editorId ?? UUID().uuidString, name: providerName("agy"),
                                baseUrl: "", model: "", reasoningEffort: "", kind: "agy", executablePath: path)
        run { [self] in
            let progress = "正在检查 Antigravity CLI…"
            status.stringValue = progress
            var request = BridgeRequest("aiCheckAgy")
            request.aiProfile = profile
            do {
                let checked: Bool = try await Bridge.required(request)
                try Task.checkCancellation()
                guard checked else { throw BridgeError(message: "Antigravity CLI 连接检查未完成。") }
                if status.stringValue == progress {
                    status.stringValue = currentAgyPath() == path ? "Antigravity CLI 连接可用。" : ""
                }
            } catch {
                if currentAgyPath() == path { throw error }
                if !Task.isCancelled && status.stringValue == progress { status.stringValue = "" }
            }
        }
    }

    private func authorize(_ profile: AIProfile) {
        if authorizationTitle != nil { cancelAuthorization(); return }
        run { [self] in
            let prior = try AIOAuth.account(for: profile)
            let account = try await signIn(initialLabel: prior == nil ? "登录 ChatGPT" : "重新授权", prior: prior)
            try Task.checkCancellation()
            try AIOAuth.store(account, for: profile)
            refreshAuthorizationUI(account)
            status.stringValue = "已完成授权。"
            if profiles.activeProfileId == profile.id {
                modelDirectory.profileChanged(profiles.active, credentialsChanged: true)
                loadActiveModels()
            }
        }
    }

    private func signIn(initialLabel: String, prior: AIOAuthAccount?) async throws -> AIOAuthAccount {
        let id = operationId
        status.stringValue = "请在系统浏览器中完成授权。"
        authorizationTitle = initialLabel
        authorizationButton?.title = "取消登录"
        defer { if operationId == id { restoreAuthorizationButton() } }
        return try await AIOAuth.signIn(prior: prior, open: openAuthorization)
    }

    private func restoreAuthorizationButton() {
        if let title = authorizationTitle { authorizationButton?.title = title }
        authorizationTitle = nil
    }

    private func cancelAuthorization() {
        cancelOperation()
        status.stringValue = "已取消登录。"
    }

    private func logout(_ profile: AIProfile) {
        run { [self] in
            let wasActive = profiles.activeProfileId == profile.id
            let cleared: (account: AIOAuthAccount?, profiles: AIProfiles?) = try await commitConnection {
                guard let account = try AIOAuth.account(for: profile) else { return (nil, nil) }
                try AIOAuth.unlink(profile)
                guard wasActive else { return (account, nil) }
                var request = BridgeRequest("aiActivate")
                request.profileId = profile.id
                request.activateProfile = false
                let value: AIProfiles = try await Bridge.required(request)
                return (account, value)
            }
            if let saved = cleared.profiles { profiles = saved }
            refreshAuthorizationUI(nil)
            guard let account = cleared.account else {
                status.stringValue = "尚未登录 ChatGPT。"
                return
            }
            status.stringValue = "已清除本机登录，正在撤销远端授权。"
            let revoked = await AIOAuth.revoke(account, for: profile)
            try Task.checkCancellation()
            status.stringValue = revoked ? "已退出 ChatGPT。" : "已清除本机登录。远端撤销未确认，可在 ChatGPT 设置中断开 TeXeed。"
        }
    }

    private func refreshAuthorizationUI(_ account: AIOAuthAccount?) {
        accountLabel.stringValue = accountText(account)
        authorizationButton?.title = account == nil ? "登录 ChatGPT" : "重新授权"
        (authorizationButton?.superview as? NSStackView)?.arrangedSubviews
            .compactMap { $0 as? NSButton }.first { $0.title == "退出登录" }?.isEnabled = account != nil
    }

    private func loadActiveModels(refresh: Bool = false) {
        modelPresentation?.cancel()
        guard let profile = profiles.active else { return }
        if !refresh, let catalog = modelDirectory.catalog, catalog.profile.id == profile.id {
            displayModels(catalog)
            return
        }

        let progress = "正在刷新模型…"
        if refresh { status.stringValue = progress }
        let request = modelDirectory.load(refresh: refresh)
        guard editorId == profile.id else { return }
        let revision = modelDirectory.revision
        modelPresentation = Task { [weak self] in
            let result = await request.result
            guard let self, !Task.isCancelled, modelDirectory.revision == revision,
                  profiles.activeProfileId == profile.id, editorId == profile.id else { return }
            switch result {
            case .success(let catalog):
                if let catalog, catalog.profile.id == profile.id { displayModels(catalog) }
                if refresh && status.stringValue == progress {
                    status.stringValue = catalog?.models.isEmpty == false ? "" : "连接未提供模型列表。"
                }
            case .failure(let error):
                if refresh && status.stringValue == progress { status.stringValue = error.localizedDescription }
            }
        }
    }

    private func displayModels(_ catalog: AIComposerCatalog) {
        guard editorId == catalog.profile.id, let defaults = modelDefaults else { return }
        let editedModel = model.stringValue
        let editedEffort = effort.selectedItem?.representedObject as? String ?? ""
        let keepDraft = editedModel != defaults.model || editedEffort != defaults.effort
        modelDefaults = (catalog.profile.model, catalog.profile.reasoningEffort)
        modelOptions = catalog.models
        model.removeAllItems()
        model.addItems(withObjectValues: modelOptions.map(\.id))
        model.stringValue = keepDraft ? editedModel : catalog.profile.model
        setEfforts(keepDraft ? editedEffort : catalog.profile.reasoningEffort)
    }

    @objc private func selectedModelChanged() {
        setEfforts(effort.selectedItem?.representedObject as? String ?? "")
    }

    @objc private func clearSecretChanged() { secret.isEnabled = clearSecret.state == .off }

    private func setEfforts(_ selected: String) {
        let modelEfforts = modelOptions.first { $0.id == model.stringValue }?.reasoningEfforts ?? []
        var choices = modelEfforts.isEmpty && editorKind != "agy"
            ? ["low", "medium", "high", "xhigh"] : modelEfforts.filter { !$0.isEmpty }
        if !selected.isEmpty && !choices.contains(selected) { choices.append(selected) }
        effort.removeAllItems()
        for value in [""] + choices {
            effort.addItem(withTitle: value.isEmpty ? "默认" : value)
            effort.lastItem?.representedObject = value
        }
        effort.selectItem(at: (([""] + choices).firstIndex(of: selected) ?? 0))
    }
}

@MainActor private final class AIConnectionDeleteButton: ActionButton {
    override var acceptsFirstResponder: Bool { isEnabled }
}

@MainActor private final class AISettingsDocument: NSView {
    override var isFlipped: Bool { true }
}

@MainActor private final class AIConnectionSwitch: NSSwitch {
    private let change: () -> Void
    private let active: Bool
    init(title: String, enabled: Bool, change: @escaping () -> Void) {
        self.change = change
        active = enabled
        super.init(frame: .zero)
        setAccessibilityLabel(title)
        toolTip = title
        state = enabled ? .on : .off
        target = self
        action = #selector(toggle)
    }
    required init?(coder: NSCoder) { nil }
    @objc private func toggle() {
        state = active ? .on : .off
        change()
    }
}
