import AppKit

@MainActor final class AIRevisionHistoryDialog: NSObject, NSWindowDelegate {
    private let window: TeXeedWindow
    private let reader = AIWorkspaceView(frame: .zero, historyOnly: true)
    private let chooser = AIRevisionVersionPicker(frame: .zero, pullsDown: false)
    private lazy var choicesPopup = AIComposerChoicesPopup()
    private var choices: [AIComposerChoice] = []
    private weak var projectWindow: NSWindow?
    private let versions: [AIRevisionRecord]
    private let load: (@MainActor (String) async throws -> AIRevisionHistoryPage)?
    private var renderedVersion: String?
    private var selection: Task<Void, Never>?
    private var restoresOwnerFocus = true
    var onClose: (() -> Void)?

    init(page: AIRevisionHistoryPage, projectRoot: String, dark: Bool,
         load: @escaping @MainActor (String) async throws -> AIRevisionHistoryPage) {
        self.versions = page.versions
        self.load = load
        window = Self.makeWindow(title: "第 \(page.turnNumber) 轮 · 编辑历史", size: NSSize(width: 720, height: 560))
        window.minSize = NSSize(width: 131, height: 35.5)
        super.init()
        arrange(projectRoot: projectRoot, dark: dark)
        install(page)
    }

    init(quote: AIAnswerAnchor, turnNumber: Int, projectRoot: String?, dark: Bool) {
        versions = []
        load = nil
        window = Self.makeWindow(title: "第 \(turnNumber) 轮 · 批注时的原文", size: NSSize(width: 680, height: 400))
        super.init()
        arrange(projectRoot: projectRoot, dark: dark)
        reader.displayHistoricalQuote(quote)
    }

    func attach(over owner: NSWindow) {
        let origin = NSPoint(x: owner.frame.midX - window.frame.width / 2, y: owner.frame.midY - window.frame.height / 2)
        projectWindow = owner
        window.setFrameOrigin(origin)
        if !versions.isEmpty { _ = window.makeFirstResponder(window) }
        owner.addChildWindow(window, ordered: .above)
    }

    func open(over owner: NSWindow) {
        attach(over: owner)
        window.makeKeyAndOrderFront(nil)
        if !versions.isEmpty { _ = window.makeFirstResponder(window) }
    }

    func close(restoringFocus: Bool = true) {
        restoresOwnerFocus = restoringFocus
        window.close()
    }

    func windowWillClose(_ notification: Notification) {
        selection?.cancel()
        if !versions.isEmpty { choicesPopup.close(restoreAnchor: false) }
        let shouldRestore = restoresOwnerFocus && !versions.isEmpty && window.isKeyWindow && NSApp.isActive
        let owner = projectWindow
        owner?.removeChildWindow(window)
        if shouldRestore, let owner {
            let frontHistory = NSApp.orderedWindows.first {
                $0 !== window && $0.parent === owner && $0.isVisible &&
                    $0.accessibilityIdentifier() == "TeXeed.AI.RevisionHistoryWindow"
            }
            (frontHistory ?? owner).makeKey()
        }
        onClose?()
    }

    private static func makeWindow(title: String, size: NSSize) -> TeXeedWindow {
        let style: NSWindow.StyleMask = [.titled, .closable, .resizable]
        let content = TeXeedWindow.contentRect(forFrameRect: NSRect(origin: .zero, size: size), styleMask: style)
        let window = TeXeedWindow(contentRect: content, styleMask: style, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = title
        window.contentMinSize = NSSize(width: 360, height: 220)
        return window
    }

    private func arrange(projectRoot: String?, dark: Bool) {
        window.delegate = self
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let content = NSView()
        paint(content, Palette(dark: dark).editor)
        window.contentView = content
        reader.setProjectRoot(projectRoot)
        reader.applyTheme(dark: dark)
        guard !versions.isEmpty else {
            let stack = NSStackView(views: [reader])
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
            addPinned(stack, to: content)
            reader.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 16).isActive = true
            reader.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -16).isActive = true
            reader.setContentHuggingPriority(.defaultLow, for: .vertical)
            return
        }
        reader.configureRevisionHistoryLayout()
        window.setAccessibilityIdentifier("TeXeed.AI.RevisionHistoryWindow")
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = ISO8601DateFormatter()
        let display = DateFormatter()
        display.locale = Locale(identifier: "en_US_POSIX")
        display.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let menu = NSMenu()
        menu.autoenablesItems = false
        for record in versions {
            let author = record.id == "original" ? "原答 · AI" : record.author == "user" ? "用户" : "AI"
            let time = record.at.flatMap { precise.date(from: $0) ?? date.date(from: $0) }
            let title = time.map { display.string(from: $0) + "　" + author } ?? author
            choices.append(.init(id: record.id, label: title))
            menu.addItem(NSMenuItem(title: title, action: nil, keyEquivalent: ""))
        }
        chooser.menu = menu
        chooser.palette = Palette(dark: dark)
        chooser.focusRingType = .none
        chooser.target = self
        chooser.action = #selector(changeVersion)
        chooser.setAccessibilityLabel("编辑版本")
        chooser.setAccessibilityIdentifier("TeXeed.AI.HistoryVersionPicker")
        chooser.onOpen = { [weak self] mouse in self?.openChoices(mouse: mouse) }
        chooser.onStep = { [weak self] step in self?.chooseAdjacent(step) }

        let body = HistoryContent(picker: chooser, reader: reader)
        body.frame = content.bounds
        body.autoresizingMask = [.width, .height]
        content.addSubview(body)
        body.needsLayout = true
        body.layoutSubtreeIfNeeded()
        window.onKeyDown = { [weak self] event in
            guard let self, event.keyCode == 48, window.firstResponder === window,
                  event.modifierFlags.intersection([.option, .control, .command]).isEmpty else { return false }
            return window.makeFirstResponder(chooser)
        }
    }

    private func openChoices(mouse: Bool) {
        choicesPopup.show(choices, selectedID: versions.indices.contains(chooser.indexOfSelectedItem) ? versions[chooser.indexOfSelectedItem].id : nil,
                          anchor: chooser, workspace: reader, openedFromMouse: mouse, historyVersionPicker: true) { [weak self] id in
            guard let self, let index = versions.firstIndex(where: { $0.id == id }) else { return }
            selectVersion(index)
        }
    }

    private func chooseAdjacent(_ step: Int) {
        let index = chooser.indexOfSelectedItem + step
        if versions.indices.contains(index) { selectVersion(index) }
    }

    private func selectVersion(_ index: Int) {
        chooser.selectItem(at: index)
        chooser.needsDisplay = true
        changeVersion()
    }

    private final class HistoryContent: NSView {
        let picker: NSView
        let reader: NSView
        override var isFlipped: Bool { true }

        init(picker: NSView, reader: NSView) {
            self.picker = picker
            self.reader = reader
            super.init(frame: .zero)
            clipsToBounds = true
            addSubview(picker)
            addSubview(reader)
        }

        required init?(coder: NSCoder) { nil }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            needsLayout = true
        }

        override func layout() {
            super.layout()
            // Keep the Windows client footprint inside the platform title bar.
            let nativeCaption = window.map { $0.frame.height - bounds.height } ?? 29
            let leading: CGFloat = 6.5 + 16
            let top: CGFloat = 29 - nativeCaption + 16
            let width = max(0, bounds.width - 2 * leading)
            picker.frame = NSRect(x: leading, y: top, width: width, height: AIRevisionVersionPicker.height)
            let readY = picker.frame.maxY + 10
            reader.frame = NSRect(x: leading, y: readY, width: width, height: max(0, bounds.height - leading - readY))
        }
    }

    private func install(_ page: AIRevisionHistoryPage) {
        renderedVersion = page.versionId
        chooser.selectItem(at: versions.firstIndex(where: { $0.id == page.versionId }) ?? 0)
        chooser.needsDisplay = true
        reader.displayHistory(page)
    }

    @objc private func changeVersion() {
        let index = chooser.indexOfSelectedItem
        guard versions.indices.contains(index), let load else { return }
        let id = versions[index].id
        selection?.cancel()
        guard id != renderedVersion else { return }
        selection = Task { [weak self] in
            do {
                let page = try await load(id)
                guard !Task.isCancelled, let self else { return }
                install(page)
            } catch {
                guard !Task.isCancelled, let self else { return }
                if let index = versions.firstIndex(where: { $0.id == self.renderedVersion }) { chooser.selectItem(at: index) }
                NSAlert(error: error).beginTeXeedSheetModal(for: window)
            }
        }
    }
}
