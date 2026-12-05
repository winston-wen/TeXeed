import AppKit

@MainActor final class AIRevisionHistoryDialog: NSObject, NSWindowDelegate {
    private let window: TeXeedWindow
    private let reader = AIWorkspaceView(frame: .zero, historyOnly: true)
    private let chooser = NSPopUpButton()
    private let versions: [AIRevisionRecord]
    private let load: (@MainActor (String) async throws -> AIRevisionHistoryPage)?
    private var renderedVersion: String?
    private var selection: Task<Void, Never>?
    var onClose: (() -> Void)?

    init(page: AIRevisionHistoryPage, projectRoot: String, dark: Bool,
         load: @escaping @MainActor (String) async throws -> AIRevisionHistoryPage) {
        self.versions = page.versions
        self.load = load
        window = Self.makeWindow(title: "第 \(page.turnNumber) 轮 · 编辑历史", size: NSSize(width: 720, height: 560))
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

    func open(over owner: NSWindow) {
        let origin = NSPoint(x: owner.frame.midX - window.frame.width / 2, y: owner.frame.midY - window.frame.height / 2)
        window.setFrameOrigin(origin)
        owner.addChildWindow(window, ordered: .above)
        window.makeKeyAndOrderFront(nil)
    }

    func close() { window.close() }

    func windowWillClose(_ notification: Notification) {
        selection?.cancel()
        window.parent?.removeChildWindow(window)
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
        var views: [NSView] = []
        if !versions.isEmpty {
            let precise = ISO8601DateFormatter()
            precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let date = ISO8601DateFormatter()
            let display = DateFormatter()
            display.dateFormat = "yyyy-MM-dd HH:mm:ss"
            let menu = NSMenu()
            menu.autoenablesItems = false
            for record in versions {
                let author = record.id == "original" ? "原答 · AI" : record.author == "user" ? "用户" : "AI"
                let local = record.at.flatMap { precise.date(from: $0) ?? date.date(from: $0) }
                let title = local.map { display.string(from: $0) + "　" + author } ?? author
                menu.addItem(NSMenuItem(title: title, action: nil, keyEquivalent: ""))
            }
            chooser.menu = menu
            chooser.target = self
            chooser.action = #selector(changeVersion)
            chooser.setAccessibilityLabel("编辑版本")
            views.append(chooser)
        }
        views.append(reader)
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        stack.spacing = 10
        addPinned(stack, to: content)
        for view in views {
            view.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 16).isActive = true
            view.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -16).isActive = true
        }
        reader.setContentHuggingPriority(.defaultLow, for: .vertical)
    }

    private func install(_ page: AIRevisionHistoryPage) {
        renderedVersion = page.versionId
        chooser.selectItem(at: versions.firstIndex(where: { $0.id == page.versionId }) ?? 0)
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
