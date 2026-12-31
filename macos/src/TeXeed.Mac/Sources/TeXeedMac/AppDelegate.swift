import AppKit
import Darwin
import UniformTypeIdentifiers

@main struct TeXeedMain {
    @MainActor static func main() {
        signal(SIGPIPE, SIG_IGN)
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.setActivationPolicy(.regular)
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation, NSMenuDelegate {
    private let state = Workspace()
    private lazy var home = WelcomeView(frame: NSRect(x: 0, y: 0, width: 1260, height: 767))
    private lazy var workspace = WorkspaceView(frame: NSRect(x: 0, y: 0, width: 1260, height: 767))
    private let window: TeXeedWindow
    private var fullscreenMenu: FullscreenMenu?
    private struct ConversationTab {
        let view: AIWorkspaceView
        let controller: AIWorkspaceController
        var title = "新对话"
    }
    private lazy var implicitAI = makeAIController(for: workspace.aiPane)
    private var conversationTabs: [String: ConversationTab] = [:]
    private var conversationOrder: [String] = []
    private var retiringConversations: [String: AIWorkspaceController] = [:]
    private var conversationCleanup: [String: Task<Void, Never>] = [:]
    private struct ConversationFocusWrite {
        let id: String
        let token: UUID
        let task: Task<Void, Never>
    }
    private var conversationFocusWrites: [String: ConversationFocusWrite] = [:]
    // A document selection may target a background conversation without switching the visible tab.
    private var documentAnnotationTarget: AIWorkspaceController {
        recentConversationID.flatMap { conversationTabs[$0]?.controller } ?? ai
    }
    private var recentConversationID: String?
    private var openingNewConversation = false
    private var storedDocumentAnnotations: AIPendingDocumentAnnotations?
    private var storedSourceAnnotationTargets: [SourceAnnotationTarget] = []
    private var storedDocumentAnnotationsRead: Task<Void, Never>?
    private var ai: AIWorkspaceController {
        if let key = focusedWorkspaceTab, let id = Self.conversationID(for: key), let tab = conversationTabs[id] { return tab.controller }
        return recentConversationID.flatMap { conversationTabs[$0]?.controller } ?? implicitAI
    }
    private let aiComposerModels: AIComposerModelDirectory
    private let aiSettingsPane: AISettingsView
    private let aiHistoryPane = AIHistoryView(frame: .zero)
    private var aiHistoryMenu = NSMenu(title: "AI")
    private var aiHistoryOpen = false
    private var finishingHistoryEdit = false
    private var aiRecent: [AIHistoryEntry] = []
    private var displayedAIRecent: [AIHistoryEntry]?
    private var trackingAIHistoryMenu = false
    private struct AIRecentStamp: Equatable {
        let title: String
        let markedSend: String?
        let lastTurnID: String?
    }
    private var aiRecentStamps: [String: AIRecentStamp] = [:]
    private var aiRecentRefresh: Task<Void, Never>?
    private var nextAIChatSourceTopLeft: NSPoint?
    private let welcomeSettings = NSView()
    private let welcomeSettingsContent = NSView()
    private let recentsMenu = NSMenu(title: "最近打开")
    private let defaults = UserDefaults.standard
    private var recents: [String] = []
    private var dark = true
    private var wordWrap = true
    private var invert = true
    private var crop = true
    private var compressWhitespace = true
    private struct SidebarSearch: Equatable {
        let query: String
        let scope: Workspace.SearchScope

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.scope == rhs.scope && lhs.query.utf16.elementsEqual(rhs.query.utf16)
        }
    }
    private var sidebarSearch: SidebarSearch?
    private var searchResults: [IndexEntry] = []
    private var searchTask: Task<Void, Never>?
    private var syncTask: Task<Void, Never>?
    private var reverseCaretTask: Task<Void, Never>?
    private var reverseViewportTask: Task<Void, Never>?
    private weak var followSourceEditor: SourceEditor?
    private var followSourcePath: String?
    private var sourceFollowIsViewport = false
    private var sourceFollowStart: (caret: (line: Int, column: Int), viewport: (line: Int, column: Int))?
    private struct PreviewFollowTarget {
        let session: Int
        let generation: Int
        let point: PDFPoint
        let centerBounds: Bool
        let pageStart: Bool
    }
    private var pendingFollowPDF: [String: PreviewFollowTarget] = [:]
    private struct SourceFollowTarget {
        let entry: String
        let session: Int
        let generation: Int
        let point: SourcePoint
    }
    private var pendingFollowCaret: [String: SourceFollowTarget] = [:]
    private var pendingFollowViewport: [String: SourceFollowTarget] = [:]
    private var isPDFReadingManually = false
    private var waitForSourceGesture = false
    private var aiTabOpen = false
    private var welcomeAISettingsOpen = false
    private var aiSettingsTabOpen = false
    private var relationshipOrder: [String] = []
    private var relationshipTabs: [String: AIConversationGraph] = [:]
    private var relationshipMetadata: [AIConversationRelation]?
    private var relationshipRead: Task<Void, Never>?
    private var pendingBaseSelection: String?
    private var restoringSavedTabs = false
    private let displayPrefersCurrentGrid: (NSScreen?) -> Bool

    private var prefersCurrentGrid: Bool { !restoringDocument && displayPrefersCurrentGrid(window.screen) }

    private static func defaultGridPolicy(for screen: NSScreen?) -> Bool {
        guard let display = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
        let id = display.uint32Value
        let size = CGDisplayScreenSize(id)
        return WorkspaceDisplayPolicy.prefersCurrentGrid(widthMillimeters: size.width, heightMillimeters: size.height,
            builtInApple: CGDisplayIsBuiltin(id) != 0 && CGDisplayVendorNumber(id) == 0x610)
    }
    private var baseTabInteraction = 0
    private var focusedBaseTab: String? { workspace.activeBaseTab(in: workspace.baseTabLayout.focused) }
    private var focusedPDFDockID: String?
    private var focusedWorkspaceTab: String? {
        focusedPDFDockID.flatMap { workspace.additionalDocks.layoutState?.group(id: $0)?.active } ?? focusedBaseTab
    }
    private var focusedWorkspaceTabLocation: WorkspaceTabLocation? {
        focusedWorkspaceTab.flatMap { workspace.tabLocation(owning: $0) }
    }

    private func switchWorkspaceTab(_ direction: Int, wrapping: Bool) -> Bool {
        guard state.entry != nil, window.attachedSheet == nil, NSApp.modalWindow == nil else { return false }
        let keyboardLocation = wrapping ? workspace.tabLocation(containing: window.firstResponder) : nil
        guard !state.opening, let location = keyboardLocation ?? focusedWorkspaceTabLocation else { return wrapping }
        if wrapping, waitForMarkdownEdit({ _ = $0.switchWorkspaceTab(direction, wrapping: true) }) { return true }
        let changed = workspace.switchTab(in: location, direction: direction, wrapping: wrapping,
                                          focusTitle: wrapping && window.isKeyWindow)
        if changed, wrapping, let key = workspace.activeTab(in: location) {
            if let id = Self.conversationID(for: key) { conversationTabs[id]?.view.focusComposer() }
            else if key == Self.aiTab { workspace.aiPane.focusComposer() }
        }
        return changed || wrapping
    }

    private var showingAI: Bool { focusedWorkspaceTab == Self.aiTab || focusedWorkspaceTab.flatMap(Self.conversationID(for:)) != nil }
    private var showingAISettings: Bool { state.entry == nil ? welcomeAISettingsOpen : focusedWorkspaceTab == Self.aiSettingsTab }
    private var hiddenPreviews: Set<String> = []
    private var primaryPreviewEntry: String?
    private var basePDFEntries: [WorkspaceTabGroup: String] = [:]
    private var basePDFFiles: [WorkspaceTabGroup: String] = [:]
    private weak var markingPDFPreview: PDFPreview?
    private struct PendingPreviewActivation {
        weak var preview: PDFPreview?
        let entry: String
        let projectSession: Int
        let pdfGeneration: Int?
        let action: PDFPreview.ActivatedAction?
    }
    private var pendingPreviewActivation: PendingPreviewActivation?
    private var previewInputSequence = 0
    private var dockEdge = AdditionalPDFDocks.Edge.right
    private var dockFiles: [String: String] = [:]
    private var previewReadings: [String: PDFReadingState] = [:]
    private var closedPrintViewports: [String: (session: Int, pdfPath: String, generation: Int, viewport: PDFPrintViewport)] = [:]
    private var persistenceTask: Task<Void, Never>?
    private var collapsed: Set<String> = []
    private var expandedFileDirectories: Set<String> = []
    private var collapsedSearchDirectories: Set<String> = []
    private var favorites: [String] = []
    private var restoredRoot: String?
    private var lastRestoredProject: String?
    private var restoredIdentity: String?
    private var viewSession: ProjectViewSession?
    private var openingView: ProjectViewSession?
    private var reportedViewConflict = false
    private var lastRestoredWindowSession: Int?
    private var projectWasOpening = false
    private var sidebarCache: (root: String, date: Date, catalog: ProjectFileCatalog)?
    private var sidebarCatalogDirty = false
    private var sidebarCatalogNeedsDisplay = false
    private var directoryObserver: ProjectDirectoryObserver?
    private var directoryRefresh: Task<Void, Never>?
    private var directoryScan: (id: UUID, worker: Task<ProjectFileCatalog?, Never>)?
    private var directoryRevision = 0
    private var pendingFileExpansion: (query: String, expanded: Bool)?
    private var pendingURLs: [URL] = []
    private var restoringDocument = false

    init(window: TeXeedWindow? = nil, displayPrefersCurrentGrid: ((NSScreen?) -> Bool)? = nil) {
        self.displayPrefersCurrentGrid = displayPrefersCurrentGrid ?? Self.defaultGridPolicy
        let models = AIComposerModelDirectory()
        aiComposerModels = models
        aiSettingsPane = AISettingsView(modelDirectory: models)
        self.window = window ?? TeXeedWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1260, height: 795),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        super.init()
        self.window.onKeyDown = { [weak window = self.window] event in
            guard let window else { return false }
            return AIWorkspaceView.handleBookmarkShortcut(event, in: window)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        restoreSettings()
        configureMenu()
        configureWindow()
        connect()
        update()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if let url = pendingURLs.first {
            open(url.path)
            pendingURLs.removeAll()
        } else if let path = CommandLine.arguments.dropFirst().first, !path.hasPrefix("-") {
            open(path)
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard window.contentView != nil else { pendingURLs += urls; return }
        if let url = urls.first { open(url.path) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { window.makeKeyAndOrderFront(nil) }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if waitForConversationSaves(nil, { _ in sender.terminate(nil) }) { return .terminateCancel }
        if waitForHistoryEdit({ _ in sender.terminate(nil) }) { return .terminateCancel }
        if waitForMarkdownEdit({ _ in sender.terminate(nil) }) { return .terminateCancel }
        persistView()
        guard state.closeProject(afterSaving: { sender.terminate(nil) }) else { return .terminateCancel }
        window.discardPendingProjectPlacement()
        let settingsCleanup = aiSettingsPane.close()
        let cleanup = aiControllers.filter(\.hasCleanup)
        let retiring = Array(conversationCleanup.values)
        let focusWrites = conversationFocusWrites.values.map(\.task)
        if settingsCleanup != nil || !cleanup.isEmpty || !retiring.isEmpty || !focusWrites.isEmpty {
            Task {
                await settingsCleanup?.value
                for task in focusWrites { await task.value }
                for task in retiring { await task.value }
                for controller in cleanup { await controller.finishCleanup() }
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
        return .terminateNow
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if waitForConversationSaves(nil, { [weak sender] _ in sender?.performClose(nil) }) { return false }
        if waitForHistoryEdit({ [weak sender] _ in sender?.performClose(nil) }) { return false }
        if waitForMarkdownEdit({ [weak sender] _ in sender?.performClose(nil) }) { return false }
        persistView()
        return state.closeProject(afterSaving: { [weak sender] in sender?.performClose(nil) })
    }

    func windowDidResize(_ notification: Notification) {
        queueViewPersistence()
    }

    func windowDidMove(_ notification: Notification) {
        if state.projectPath != nil { queueViewPersistence() }
    }

    func windowDidMiniaturize(_ notification: Notification) { queueViewPersistence() }
    func windowDidDeminiaturize(_ notification: Notification) { queueViewPersistence() }

    func applicationDidBecomeActive(_ notification: Notification) { window.resumeProjectFullscreenRestore() }
    func windowDidBecomeKey(_ notification: Notification) { window.resumeProjectFullscreenRestore() }
    func windowDidEndSheet(_ notification: Notification) { window.resumeProjectFullscreenRestore() }
    func windowWillClose(_ notification: Notification) {
        window.discardPendingProjectPlacement()
        fullscreenMenu?.stop()
        fullscreenMenu = nil
    }

    func windowWillEnterFullScreen(_ notification: Notification) { window.windowWillChangeFullscreen(entering: true) }

    func windowDidEnterFullScreen(_ notification: Notification) {
        window.windowDidChangeFullscreen(entered: true)
        startFullscreenMenu()
        queueViewPersistence()
    }

    func windowWillExitFullScreen(_ notification: Notification) {
        window.windowWillChangeFullscreen(entering: false)
        fullscreenMenu?.stop()
        fullscreenMenu = nil
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        window.windowDidChangeFullscreen(entered: false)
        queueViewPersistence()
    }

    func windowDidFailToEnterFullScreen(_ sender: NSWindow) {
        window.windowFailedToChangeFullscreen(entering: true)
        queueViewPersistence()
    }

    func windowDidFailToExitFullScreen(_ sender: NSWindow) {
        window.windowFailedToChangeFullscreen(entering: false)
        startFullscreenMenu()
        queueViewPersistence()
    }

    private func startFullscreenMenu() {
        if fullscreenMenu == nil, let menu = NSApp.mainMenu { fullscreenMenu = FullscreenMenu(window: window, mainMenu: menu) }
    }

    func windowDidResignKey(_ notification: Notification) {
        fullscreenMenu?.close()
        window.cancelCaptionAdjustment()
    }

    private func configureWindow() {
        window.title = "TeXeed"
        window.titlebarAppearsTransparent = true
        window.editProjectTitle = { [weak self] point in
            guard let self, !state.opening, let project = state.entry?.project else { return false }
            let session = state.projectSession
            return ProjectTitleEditor.begin(in: window, at: point, alias: project.configuredName ?? "") { [weak self] value in
                guard let self, state.projectSession == session, value != (project.configuredName ?? "") else { return }
                Task {
                    do { try await self.state.saveProjectName(value, session: session) }
                    catch { self.present(error) }
                }
            }
        }
        window.styleMask.remove(.fullSizeContentView)
        window.minSize = NSSize(width: 280, height: 320)
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.center()
        window.setFrameAutosaveName("TeXeed Main")
        window.enableCaptionMenu(maximized: defaults.bool(forKey: "captionMaximized")) { [weak self] maximized in
            self?.defaults.set(maximized, forKey: "captionMaximized")
        }
        let container = DropSurface(frame: NSRect(origin: .zero, size: window.contentRect(forFrameRect: window.frame).size))
        container.autoresizingMask = [.width, .height]
        container.onFile = { [weak self] in self?.open($0.path) }
        window.contentView = container
        addPinned(home, to: container)
        addPinned(workspace, to: container)
        buildWelcomeSettings(in: container)
        applyTheme()
    }

    private func buildWelcomeSettings(in container: NSView) {
        addPinned(welcomeSettings, to: container)
        let close = ActionButton("← 返回欢迎页") { [weak self] in
            self?.closePreview(Self.aiSettingsTab)
        }
        let header = NSStackView(views: [close, NSView()])
        header.orientation = .horizontal
        header.edgeInsets = NSEdgeInsets(top: 5, left: 16, bottom: 5, right: 16)
        header.alignment = .centerY
        let page = NSStackView(views: [header, welcomeSettingsContent])
        page.orientation = .vertical
        page.alignment = .leading
        page.spacing = 0
        addPinned(page, to: welcomeSettings)
        header.widthAnchor.constraint(equalTo: page.widthAnchor).isActive = true
        welcomeSettingsContent.widthAnchor.constraint(equalTo: page.widthAnchor).isActive = true
        header.heightAnchor.constraint(equalToConstant: 40).isActive = true
    }

    private func connect() {
        workspace.allowedTouchTypes.insert(.indirect)
        window.onSwitchWorkspaceTab = { [weak self] in self?.switchWorkspaceTab($0, wrapping: $1) ?? false }
        window.canSwipeWorkspaceTabs = { [weak self] in
            guard let self, let location = focusedWorkspaceTabLocation, !workspace.isHiddenOrHasHiddenAncestor else { return false }
            return workspace.tabs(in: location).count > 1
        }
        window.onCancelPointerGesture = { [weak self] in self?.workspace.cancelSidebarReorder() ?? false }
        window.onSecondaryPointer = { [weak self] in self?.cancelPendingPreviewActivation() }
        window.onTabGridPress = { [weak self] path in
            guard let self else { return }
            if let group = workspace.additionalDocks.layoutState?.group(containing: path) {
                guard group.id != focusedPDFDockID else { return }
                selectDockedPreview(group.active)
            } else if let group = workspace.baseTabLayout.group(owning: path), let active = workspace.activeBaseTab(in: group) {
                guard active != focusedWorkspaceTab else { return }
                requestBaseSelection(active)
            } else { return }
            queueViewPersistence()
        }
        window.onTabMenuOpening = { [weak self] in
            guard let self, let source = workspace.sourceEditors.first(where: \.hasDocumentKeyboardFocus),
                  let path = source.documentPath else { return }
            guard focusedWorkspaceTab != WorkspaceView.sourceTabKey(path) else { return }
            selectSourceFromEditor(path)
            queueViewPersistence()
        }
        window.onPrimaryPointer = { [weak self] point in
            guard let self else { return }
            cancelPendingPreviewActivation()
            guard let root = state.entry?.project.root else { return }
            if let (entry, preview) = workspace.additionalDocks.activePreview(atWindowPoint: point) {
                activateVisiblePreview(preview, entry: entry, takingReadingFocus: true)
                return
            }
            guard let key = workspace.activeTab(atWindowPoint: point) else { return }
            if state.entries[key] != nil, let preview = previewForEntry(key) {
                let insidePreview = preview.bounds.contains(preview.convert(point, from: nil))
                if !insidePreview { focusedAIRevision?.focusRenderedParagraph() }
                activateVisiblePreview(preview, entry: key, takingReadingFocus: insidePreview)
                return
            }
            if let id = Self.conversationID(for: key), recentConversationID != id {
                rememberConversationFocus(id, root: root)
                synchronizeDocumentAnnotationPins()
            }
            guard key != focusedWorkspaceTab else { return }
            requestBaseSelection(key)
            queueViewPersistence()
        }
        home.onOpen = { [weak self] in self?.openPanel() }
        home.onNew = { [weak self] in self?.newDocument() }
        home.onOpenRecent = { [weak self] in self?.open($0, separate: true) }
        home.onRemoveRecents = { [weak self] paths in
            guard let self else { return }
            self.recents.removeAll { paths.contains($0) }
            self.saveRecents()
        }
        home.onOpenExample = { [weak self] in self?.openExample() }
        home.onAISettings = { [weak self] in self?.aiSettings() }
        aiHistoryPane.openConversationIDs = { [weak self] in
            guard let self else { return [] }
            return Set(conversationOrder).union(retiringConversations.keys)
        }
        aiHistoryPane.onOpenConversation = { [weak self] id in
            guard let self else { return }
            openAIConversation(id, focusWorkspace: true,
                               destination: workspace.tabLocation(owning: Self.aiHistoryTab) ?? focusedWorkspaceTabLocation)
        }
        aiHistoryPane.onFocusAfterPaging = { [weak self] in
            guard let self else { return false }
            return workspace.advanceHistoryFocus(from: aiHistoryPane)
        }
        aiHistoryPane.beforeMutation = { [weak self] in
            guard let self, let root = state.entry?.project.root else { return }
            try await flushAIHistoryWrites(root: root)
        }
        aiHistoryPane.onMutation = { [weak self] mutation in self?.applyHistoryMutation(mutation) }
        window.canRestoreProjectPlacement = { [weak self] in self?.state.opening == false }
        state.onSVG = { [weak self] url in
            guard let self else { return }
            guard let image = AIReadingPictures.localImage(url) else {
                state.updateStatusMessage("无法预览 SVG，请检查格式和文件大小（上限 8 MiB）。")
                return
            }
            AIImagePreview.present(image: image, alternative: url.lastPathComponent, from: workspace, dark: dark)
        }
        state.onState = { [weak self] in
            guard let self else { return }
            let finishedOpening = projectWasOpening && !state.opening
            projectWasOpening = state.opening
            update()
            schedulePendingPreviewActivation()
            if finishedOpening { window.resumeProjectFullscreenRestore() }
        }
        state.onStatusMessage = { [weak self] status in
            guard let self else { return }
            workspace.setStatus(status, building: state.building, available: state.entry?.project.isMarkdown == false)
        }
        state.onError = { [weak self] in self?.present($0) }
        state.onRenameSaveError = { [weak self] error in
            guard let self else { return }
            let alert = NSAlert(error: error)
            // The save warning must be acknowledged before the naming sheet can finish.
            alert.alertStyle = .critical
            await withCheckedContinuation { continuation in
                alert.beginSheetModal(for: self.window) { _ in continuation.resume() }
            }
        }
        state.onPreview = { [weak self] path in
            guard let self, let entry = state.mainPath else { return }
            if workspace.additionalDocks.paths.contains(entry) {
                showDockPDF(entry, pdf: path, force: true)
            } else if let group = workspace.baseTabLayout.group(owning: entry), workspace.activeBaseTab(in: group) == entry {
                loadBasePDF(group, entry: entry, pdf: path, force: true)
            }
            updatePreviewStatus()
        }
        state.onAICompilePreview = { [weak self] path, pdf in self?.publishAICompilePreview(path, pdf: pdf) == true }
        for group in WorkspaceTabGroup.allCases { connectSourceEditor(workspace.sourceEditor(in: group)) }
        workspace.onDockSourceEditor = { [weak self] editor in self?.connectSourceEditor(editor) }
        workspace.configureTabExport = { [weak self] in self?.configureTabExport($0, entry: $1) }
        workspace.additionalDocks.configureTabExport = workspace.configureTabExport
        workspace.onCloseWorkspaceTabs = { [weak self] keys in self?.closeWorkspaceTabs(keys) }
        workspace.onRenameConversationTab = { [weak self] key in self?.renameAIConversationTab(key) }
        workspace.onMarkdownTableError = { [weak self] message in self?.state.updateStatus(message) }
        wirePDFAnnotations(workspace.preview, for: nil)
        for group in WorkspaceTabGroup.allCases {
            let pdf = workspace.pdfPreview(in: group)
            pdf.onUserScroll = { [weak self] in
                guard let self else { return }
                if basePDFEntries[group] == state.mainPath {
                    isPDFReadingManually = true
                    syncTask?.cancel()
                }
                queueViewPersistence()
            }
            pdf.onInverse = { [weak self] page, x, y in
                self?.inverse(PDFPoint(page: page, x: x, y: y), entry: self?.basePDFEntries[group])
            }
        }
        workspace.onPreviewDock = { [weak self] path, destination in self?.dockPreview(path, to: destination) ?? false }
        workspace.additionalDocks.onSelect = { [weak self] key in
            if let path = WorkspaceView.sourcePath(forTabKey: key) { self?.selectSource(path) }
            else { self?.selectPreview(key) }
        }
        workspace.additionalDocks.onClose = { [weak self] paths in self?.closeWorkspaceTabs(paths) }
        workspace.additionalDocks.onInverse = { [weak self] path, page, x, y in
            self?.inverse(PDFPoint(page: page, x: x, y: y), entry: path)
        }
        workspace.additionalDocks.onUserScroll = { [weak self] path in
            if self?.state.mainPath == path {
                self?.isPDFReadingManually = true
                self?.syncTask?.cancel()
            }
            self?.queueViewPersistence()
        }
        workspace.additionalDocks.onLayoutChange = { [weak self] in
            guard let self, state.mainPath != nil else { return }
            queueViewPersistence()
        }
        workspace.onMode = { [weak self] mode in
            guard let self else { return }
            if mode != .files { pendingFileExpansion = nil }
            persistView()
            updateRows()
        }
        workspace.onRow = { [weak self] row in self?.choose(row) }
        workspace.onOpenAsEntry = { [weak self] in self?.open($0) }
        workspace.onSearch = { [weak self] _ in
            guard let self else { return }
            if workspace.mode == .files {
                pendingFileExpansion = nil
                collapsedSearchDirectories.removeAll()
            }
            updateRows()
        }
        workspace.onShowMarkdown = { [weak self] in self?.toggleMarkdown() }
        workspace.onBuild = { [weak self] in self?.build() }
        workspace.onDiagnostic = { [weak self] in self?.navigate(path: $0.path, line: $0.line, column: 1) }
        workspace.onPriority = { [weak self] path, add in self?.setPriority(path, add: add) }
        workspace.canRenameFile = { [weak self] in
            guard let self else { return false }
            return state.entry != nil && !state.opening
        }
        workspace.onRenameFile = { [weak self] path in self?.renameProjectFile(path) }
        workspace.onSidebarOrder = { [weak self] order in
            guard let self, let preferences = explorerPreferences else { return }
            do { try preferences.writeOrder(order) }
            catch {
                workspace.setSidebarOrder(preferences.loadOrder())
                present(error)
            }
        }
        workspace.onWorkspaceGeometry = { [weak self] in
            guard let self else { return }
            queueViewPersistence()
            if workspace.mode == .files, workspace.sidebarVisible,
               sidebarCache == nil || sidebarCatalogDirty || sidebarCatalogNeedsDisplay { updateRows() }
        }
        workspace.onExpandGroups = { [weak self] expanded in
            guard let self else { return }
            switch workspace.mode {
            case .files:
                let query = FilenameOrdinalSearch.query(workspace.filterText)
                if let catalog = currentFileCatalog() {
                    setFileExpansion(expanded, query: query, catalog: catalog)
                } else {
                    pendingFileExpansion = (query, expanded)
                }
            case .outline:
                collapsed = expanded ? [] : Set(state.index.outline.indices.map { "outline-\($0)" })
            default: return
            }
            updateRows()
        }
    }

    private func connectSourceEditor(_ editor: SourceEditor) {
        editor.onMarkdownLink = { [weak self] in self?.followMarkdownLink(from: $0, target: $1) }
        editor.onMarkdownError = { [weak self] problem in self?.state.updateStatus(problem) }
        editor.onChange = { [weak self, weak editor] content in
            guard let self, let path = editor?.documentPath else { return }
            state.edit(content, for: path)
        }
        editor.onUserInteraction = { [weak self, weak editor] event in
            guard let self, let editor, let path = editor.documentPath else { return }
            if pendingPreviewActivation != nil, event?.type == .keyDown, event?.keyCode == 53 { return }
            cancelPendingPreviewActivation()
            waitForSourceGesture = false
            if state.followMode == 3 {
                isPDFReadingManually = false
                reverseCaretTask?.cancel()
                reverseViewportTask?.cancel()
                pendingFollowCaret[path] = nil
                pendingFollowViewport[path] = nil
                followSourceEditor = editor
                followSourcePath = path
                sourceFollowStart = (editor.location, editor.viewportLocation)
                sourceFollowIsViewport = event == nil || event?.type == .scrollWheel
            }
            selectSourceFromEditor(path)
        }
        editor.onFormat = { [weak self, weak editor] in
            guard let self, let path = editor?.documentPath else { return }
            selectSourceFromEditor(path)
            format()
        }
        editor.onSelectionChange = { [weak self, weak editor] in
            guard let self, let path = editor?.documentPath, state.activePath == path else { return }
            workspace.updateCursor(language: language)
            if !restoringDocument && !waitForSourceGesture {
                isPDFReadingManually = false
                if state.followMode == 1 { scheduleSync(manual: false) }
                if state.followMode == 3, followSourceEditor === editor, followSourcePath == path {
                    sourceFollowIsViewport = false
                    scheduleSync(manual: false, viewport: false)
                }
            }
        }
        editor.onViewportChange = { [weak self, weak editor] in
            guard let self, let path = editor?.documentPath, state.activePath == path,
                  state.followMode == 2 || (state.followMode == 3 && followSourceEditor === editor && followSourcePath == path && sourceFollowIsViewport),
                  !restoringDocument, !waitForSourceGesture else { return }
            isPDFReadingManually = false
            scheduleSync(manual: false, viewport: true)
        }
        editor.onSync = { [weak self, weak editor] in
            guard let self, let path = editor?.documentPath else { return }
            selectSourceFromEditor(path)
            sync()
        }
        editor.previewTarget = { [weak self] path in
            guard let self, let target = correspondingEntry(path) else { return nil }
            return SourceEditor.PreviewTarget(source: path, entry: target,
                open: state.entries[target] != nil && !hiddenPreviews.contains(target),
                enabled: !state.opening && (!state.building || state.mainPath == target))
        }
        editor.onShowPreview = { [weak self] in self?.showSourcePreview(from: $0) }
        editor.onAnnotationError = { [weak self] in self?.state.updateStatus($0) }
        editor.annotationDestinations = { [weak self] in
            guard let self else { return [] }
            return annotationDestinations(preferred: documentAnnotationTarget)
        }
        editor.onAnnotationModeChanged = { [weak self, weak editor] enabled in
            guard enabled, let self else { return }
            cancelSourceMarking(except: editor)
            cancelAnswerMarking()
            cancelPDFMarking()
        }
        editor.onAnnotateSelection = { [weak self, weak editor] selection in
            guard let self, let editor, let path = editor.documentPath, let root = state.entry?.project.root else { return }
            annotationRecipient(editor.annotationDestinationID)?.createAnnotation(.init(markedSource: editor.markingSource, kind: "source", sources: selection), root: root, anchor: editor,
                                position: editor.annotationAnchor ?? NSRect(x: 12, y: editor.bounds.midY, width: 100, height: 17),
                                isCurrentSource: { [weak editor] in editor?.documentPath == path })
        }
        editor.onEditAnnotation = { [weak self] id, pin in self?.openSourceAnnotationPin(id, at: pin) }
        editor.onAnnotationViewportChanged = { [weak self, weak editor] in
            guard let self, let editor else { return }
            for controller in aiControllers { controller.closeSourceAnnotation(in: editor) }
        }
    }

    private var aiControllers: [AIWorkspaceController] {
        var seen = Set<ObjectIdentifier>()
        return ([implicitAI] + conversationTabs.values.map(\.controller) + Array(retiringConversations.values))
            .filter { seen.insert(ObjectIdentifier($0)).inserted }
    }

    private func annotationDestinations(preferred: AIWorkspaceController) -> [AIAnnotationDestination] {
        let locations = WorkspaceTabGroup.allCases.map(WorkspaceTabLocation.base) + workspace.dockTabLocations
        var result: [AIAnnotationDestination] = []
        for location in locations {
            for key in workspace.tabs(in: location) {
                guard let id = Self.conversationID(for: key), let tab = conversationTabs[id] else { continue }
                let item = AIAnnotationDestination(id: id, title: tab.title)
                if tab.controller === preferred { result.insert(item, at: 0) }
                else { result.append(item) }
            }
        }
        return result
    }

    private func refreshCrossPins() {
        let pins = Dictionary(grouping: conversationOrder.flatMap { conversationTabs[$0]?.controller.crossReferences ?? [] },
                              by: { $0.sourceConversationId })
        for (id, tab) in conversationTabs { tab.view.setExternalPins(pins[id] ?? []) }
    }

    private func annotationRecipient(_ id: String?) -> AIWorkspaceController? {
        guard let id else { return documentAnnotationTarget }
        guard let controller = conversationTabs[id]?.controller else {
            state.updateStatus("批注目标会话已关闭。")
            return nil
        }
        return controller
    }

    private func makeAIController(for view: AIWorkspaceView) -> AIWorkspaceController {
        let controller = AIWorkspaceController(view: view, window: window, composerModels: aiComposerModels)
        view.annotationDestinations = { [weak self, weak controller] in
            guard let self, let controller else { return [] }
            return annotationDestinations(preferred: controller)
        }
        controller.annotationController = { [weak self] in self?.conversationTabs[$0]?.controller }
        controller.annotationOwner = { [weak self] id in
            self?.conversationTabs.values.first { $0.controller.crossReferences.contains { $0.id == id } }?.controller
        }
        controller.onDocumentAnnotationAdded = { [weak self, weak controller] in
            guard let self, let controller, let root = state.entry?.project.root, root == controller.projectRoot,
                  let id = controller.currentConversationID, conversationTabs[id]?.controller === controller,
                  recentConversationID != id else { return }
            if conversationFocusWrites[root] != nil {
                // Serialize behind an outstanding tab change that could overwrite the annotation save.
                rememberConversationFocus(id, root: root)
            } else {
                recentConversationID = id
                if aiHistoryOpen && !aiHistoryPane.isHiddenOrHasHiddenAncestor { aiHistoryPane.refresh() }
            }
            synchronizeDocumentAnnotationPins()
        }
        controller.onPinsChanged = { [weak self] in self?.refreshCrossPins() }
        let viewportMoved = view.onReadingViewportMovement
        view.onReadingViewportMovement = { [weak self, weak view] in
            viewportMoved?()
            guard let self, let view else { return }
            for tab in conversationTabs.values { tab.controller.closeAnswerPopup(in: view) }
        }
        controller.onSettingsRequested = { [weak self] in self?.aiSettings() }
        controller.onRelationshipRequested = { [weak self] notebook, id in self?.showRelationships(notebook, id: id) }
        controller.onOpenConversation = { [weak self] id, anchor, owner, snapshot in
            self?.openAIConversation(id, revealing: anchor, owner: owner, snapshot: snapshot)
        }
        controller.onOpenBranchConversation = { [weak self] id, snapshot in
            self?.openAIConversation(id, snapshot: snapshot, focusWorkspace: true)
        }
        controller.onNavigateFromToolbar = { [weak self] id, anchor, owner, preserveSelection in
            self?.openAIConversation(id, revealing: anchor, owner: owner, focusWorkspace: true, preserveSelection: preserveSelection)
        }
        controller.onExternalReference = { [weak self] reference in self?.openWorkspaceReference(reference) }
        view.onOpenSourceReference = { [weak self, weak view, weak controller] reference in
            guard let self, let controller, let project = state.entry?.project,
                  controller.projectRoot == project.root else { return }
            if let notice = openAIChatSource(reference, in: project) { view?.showNotice(notice) }
        }
        controller.onProjectTool = { [weak self] request in
            guard let self else { throw BridgeError(message: "项目已关闭。") }
            return try await performAIProjectTool(request)
        }
        controller.onNotebookChange = { [weak self, weak controller] notebook in
            guard let self, let controller else { return }
            updateAIConversationTitles(notebook, from: controller)
            if controller === documentAnnotationTarget { synchronizeDocumentAnnotationPins() }
        }
        view.onAnnotationModeChanged = { [weak self, weak view] in
            guard let self else { return }
            cancelSourceMarking()
            cancelPDFMarking()
            cancelAnswerMarking(except: view)
        }
        return controller
    }

    private func openAIChatSource(_ reference: AIChatSourceReference, in project: Project) -> String? {
        let candidates = project.files.filter(reference.matches)
        guard let file = candidates.first, candidates.count == 1 else {
            return candidates.isEmpty ? "当前项目未找到：" + reference.relativePath
                                      : "存在同名源码，请使用项目内完整相对路径。"
        }
        let text = state.files[file.path] == nil ? file.content : state.text(for: file.path)
        let preview = AIChatSourcePreview(reference: reference, file: file, text: text, dark: dark)
        nextAIChatSourceTopLeft = preview.open(over: window, cascadeTopLeft: nextAIChatSourceTopLeft)
        return nil
    }

    private func updateAIConversationTitles(_ notebook: AINotebook, from controller: AIWorkspaceController) {
        guard let project = state.entry?.project, controller.projectRoot == project.root else { return }
        let metadata = notebook.conversationRelations
        if let relationshipMetadata {
            if relationshipMetadata != metadata {
                refreshRelationships(root: project.root)
            }
        } else {
            installRelationshipMetadata(metadata)
        }
        var changed = false
        if aiTabOpen, controller === implicitAI, let id = controller.currentConversationID {
            _ = ensureConversationTab(id, root: project.root)
            recentConversationID = id
            let key = Self.conversationKey(id)
            if case .dock = workspace.tabLocation(owning: Self.aiTab) {
                workspace.additionalDocks.renamePath(Self.aiTab, to: key)
            } else {
                workspace.renameBaseTab(Self.aiTab, to: key)
            }
            aiTabOpen = false
            changed = true
        }
        for item in metadata where conversationTabs[item.id] != nil && conversationTabs[item.id]?.title != item.title {
            conversationTabs[item.id]?.title = item.title
            changed = true
        }
        if aiHistoryOpen && !aiHistoryPane.isHiddenOrHasHiddenAncestor { aiHistoryPane.refresh() }
        if let id = controller.currentConversationID, let item = notebook.conversations.first(where: { $0.id == id }) {
            let stamp = AIRecentStamp(title: item.title, markedSend: item.lastSentAt,
                                      lastTurnID: item.turns.last(where: { !$0.sentTime.isEmpty })?.id)
            let before = aiRecentStamps.updateValue(stamp, forKey: id)
            if stamp != before, stamp.markedSend != nil || stamp.lastTurnID != nil { refreshRecentAI() }
        }
        if changed { updateTabs(project); queueViewPersistence() }
    }

    private func cancelAnswerMarking(except remaining: AIWorkspaceView? = nil) {
        let views = [workspace.aiPane] + conversationTabs.values.map(\.view)
        for view in views where view !== remaining { view.cancelAnnotation() }
    }

    private func selectSourceFromEditor(_ path: String) {
        let key = WorkspaceView.sourceTabKey(path)
        if focusedWorkspaceTab != key { requestBaseSelection(key) }
        if state.activePath != path { state.selectSource(path) }
    }

    private func cancelSourceMarking(except survivor: SourceEditor? = nil) {
        for editor in workspace.sourceEditors where editor !== survivor { editor.cancelAnnotation() }
    }

    private func update() {
        defer {
            for entry in Array(pendingFollowPDF.keys) {
                if let preview = previewForEntry(entry), !preview.isHiddenOrHasHiddenAncestor {
                    applyPendingPDFFollow(entry, to: preview)
                }
            }
            applyPendingSourceFollow()
        }
        let project = state.entry?.project
        let showWelcomeSettings = project == nil && showingAISettings
        home.isHidden = project != nil || showWelcomeSettings
        workspace.isHidden = project == nil
        welcomeSettings.isHidden = !showWelcomeSettings
        if showWelcomeSettings, aiSettingsPane.superview !== welcomeSettingsContent {
            aiSettingsPane.removeFromSuperview()
            addPinned(aiSettingsPane, to: welcomeSettingsContent)
        }
        guard let project else {
            cancelPendingPreviewActivation()
            cancelSidebarSearch()
            window.title = "TeXeed"
            window.representedURL = nil
            window.isDocumentEdited = false
            restoredRoot = nil
            observeProjectDirectory(nil)
            lastRestoredProject = nil
            if !state.opening, lastRestoredWindowSession != nil {
                lastRestoredWindowSession = nil
                window.discardPendingProjectPlacement()
            }
            restoringSavedTabs = false
            primaryPreviewEntry = nil
            basePDFEntries.removeAll()
            basePDFFiles.removeAll()
            shownPreviewPath = nil
            workspace.preview.display(nil)
            focusedPDFDockID = nil
            workspace.additionalDocks.restoreLayout(nil)
            dockFiles.removeAll()
            previewReadings.removeAll()
            closedPrintViewports.removeAll()
            waitForSourceGesture = false
            aiTabOpen = false
            aiSettingsTabOpen = false
            aiHistoryOpen = false
            aiRecent = []
            aiRecentStamps.removeAll()
            aiRecentRefresh?.cancel()
            installRecentItems()
            resetRelationships()
            closeAllAIConversations()
            storedDocumentAnnotationsRead?.cancel()
            storedDocumentAnnotations = nil
            storedSourceAnnotationTargets = []
            synchronizeDocumentAnnotationPins()
            return
        }

        if restoredRoot != project.root || restoredIdentity != project.directoryIdentity {
            restoredIdentity = project.directoryIdentity
            if let identity = project.directoryIdentity {
                if openingView?.identity == identity { viewSession = openingView }
                else { viewSession = try? ProjectViewSession(identity: identity) }
            } else { viewSession = nil }
            openingView = nil
            reportedViewConflict = false
            closeAllAIConversations()
            restoredRoot = project.root
            readPendingDocumentAnnotations(root: project.root)
            aiTabOpen = false
            aiSettingsTabOpen = false
            aiHistoryOpen = false
            aiRecent = []
            aiRecentStamps.removeAll()
            installRecentItems()
            refreshRecentAI()
            resetRelationships()
            welcomeAISettingsOpen = false
            primaryPreviewEntry = nil
            basePDFEntries.removeAll()
            basePDFFiles.removeAll()
            shownPreviewPath = nil
            focusedPDFDockID = nil
            workspace.additionalDocks.restoreLayout(nil)
            dockFiles.removeAll()
            previewReadings.removeAll()
            closedPrintViewports.removeAll()
            waitForSourceGesture = false
            if let preferences = explorerPreferences {
                favorites = preferences.loadPriority()
                workspace.setPriority(favorites)
                workspace.setSidebarOrder(preferences.loadOrder())
            }
            collapsed.removeAll()
            expandedFileDirectories.removeAll()
            collapsedSearchDirectories.removeAll()
            hiddenPreviews.removeAll()
            observeProjectDirectory(project)
            lastRestoredProject = nil
            workspace.restorePrimaryPreviewOrder(savedView(project.mainPath)?["primaryPreviewOrder"] as? [String] ?? [])
            let saved = savedView(project.mainPath)
            restoringSavedTabs = saved?["baseTabs"] != nil || saved?["dockLayout"] != nil
            let layout = (saved?["baseTabs"] as? Data).flatMap { try? JSONDecoder().decode(WorkspaceTabLayout.self, from: $0) }
            workspace.restoreBaseTabLayout(layout ?? WorkspaceTabLayout())
            if let saved {
                let dockLayout = restoredDockLayout(saved)
                let keys = (layout.map { $0.left.tabs + $0.right.tabs } ?? []) + (dockLayout?.paths ?? [])
                aiTabOpen = keys.contains(Self.aiTab)
                aiSettingsTabOpen = keys.contains(Self.aiSettingsTab)
                aiHistoryOpen = keys.contains(Self.aiHistoryTab)
                if aiHistoryOpen { aiHistoryPane.show(root: project.root, identity: project.directoryIdentity) }
                if aiSettingsTabOpen { aiSettingsPane.open() }
                var seen = Set<String>()
                relationshipOrder = keys.filter { Self.relationshipID(for: $0) != nil && seen.insert($0).inserted }
                refreshRelationships(root: project.root)
                for id in keys.compactMap(Self.conversationID(for:)) { _ = ensureConversationTab(id, root: project.root) }
                let dockFocus = (saved["focusedPDFDock"] as? String).flatMap { dockLayout?.group(id: $0)?.active }
                let savedFocus = dockFocus ?? layout.flatMap { $0[$0.focused].active }
                recentConversationID = savedFocus.flatMap(Self.conversationID(for:)) ?? conversationOrder.last
                if let dockLayout {
                    restoreDockLayout(dockLayout, view: saved)
                    if dockFocus != nil { focusedPDFDockID = saved["focusedPDFDock"] as? String }
                }
            }
            if aiTabOpen { implicitAI.show(root: project.root, identity: project.directoryIdentity) }
            if let mode = savedView(project.mainPath)?["sidebar"] as? Int, let sidebarMode = SidebarMode(rawValue: mode) {
                workspace.changeMode(sidebarMode, notify: false)
            } else {
                workspace.changeMode(.outline, notify: false)
            }
        }
        if !recents.contains(project.mainPath) || recents.first != project.mainPath {
            recents.removeAll { $0 == project.mainPath }
            recents.insert(project.mainPath, at: 0)
            recents = Array(recents.prefix(30))
            saveRecents()
        }
        let currentSource = state.activeFile?.relativePath
        implicitAI.followSource(currentSource)
        for tab in conversationTabs.values { tab.controller.followSource(currentSource) }
        workspace.setFileHeading(project.name)
        window.title = project.name + " — TeXeed"
        window.representedURL = URL(fileURLWithPath: project.mainPath)
        window.isDocumentEdited = !state.dirty.isEmpty
        workspace.setStatus(state.status, building: state.building, available: !project.isMarkdown)
        workspace.setLogs(state.previewCompilation)
        updatePreviewStatus()
        workspace.editor.completionLabels = state.index.labels.map(\.title)
        workspace.editor.completionCitations = state.index.citations.map(\.title)
        workspace.showEditor(path: state.activePath, text: state.activeText, language: language, wrap: wordWrap, editable: !state.opening && !state.runningAICommand)
        updateTabs(project)
        synchronizeDocumentAnnotationPins()
        updateRows()

        let session = state.projectSession
        let restoresPlacement = !state.opening && state.projectPath != nil && lastRestoredWindowSession != session
        let restoresView = lastRestoredProject == nil && !state.opening
        // Claim both restores before frame or source callbacks can reenter update().
        if restoresView { lastRestoredProject = project.mainPath }
        if restoresPlacement, let path = state.projectPath {
            lastRestoredWindowSession = session
            window.discardPendingProjectPlacement()
            let history = defaults.dictionary(forKey: "projectWindowPlacements")
            if let record = history?[path] as? [String: Any], let placement = ProjectWindowPlacement(record: record) {
                window.restoreProjectWindowPlacement(placement, waitsForLayout: true)
            }
        }
        if restoresView {
            restoreView(project) { [weak self] in
                guard let self, state.projectSession == session else { return }
                window.completeProjectFullscreenLayout()
            }
        } else if restoresPlacement {
            // An explicit same-root project switch keeps the existing workspace layout.
            window.completeProjectFullscreenLayout()
        }
    }

    private var shownPreviewPath: String?

    private var language: String {
        switch state.activeFile?.kind {
        case "markdown": return "Markdown"
        case "bibliography": return "BibTeX"
        default: return "LaTeX"
        }
    }

    private func updateTabs(_ project: Project) {
        let tabs = state.tabs.compactMap { path -> WorkspaceView.TabDefinition? in
            guard let file = state.files[path] else { return nil }
            let preview = correspondingEntry(path).map { state.entries[$0] != nil && !hiddenPreviews.contains($0) }
            return .init(path: path, title: file.name, selected: path == state.activePath,
                         changed: state.dirty[path] != nil, tooltip: file.relativePath, showsPreview: preview)
        }
        workspace.setTabs(tabs, selection: { [weak self] path in
            guard let self else { return }
            cancelPendingPreviewActivation()
            baseTabInteraction += 1
            selectSource(path, tabInteraction: baseTabInteraction)
        }, close: { [weak self] path in self?.closeSource(path) },
           show: { [weak self] path in self?.showSourcePreview(from: path) })
        var previews = state.entryOrder.compactMap { path -> WorkspaceView.TabDefinition? in
            guard state.entries[path]?.project.isMarkdown == false, !hiddenPreviews.contains(path) else { return nil }
            return .init(path: path, title: "预览 · " + URL(fileURLWithPath: path).lastPathComponent,
                         selected: path == (primaryPreviewEntry ?? state.mainPath))
        }
        let dockTabs = Set(workspace.additionalDocks.paths)
        let primaryPaths = previews.map(\.path).filter { !dockTabs.contains($0) }
        if primaryPreviewEntry.map({ primaryPaths.contains($0) }) != true {
            let primary = state.mainPath.flatMap { primaryPaths.contains($0) ? $0 : nil } ?? primaryPaths.first
            loadPrimaryPDF(entry: primary, pdf: primary.flatMap { state.entries[$0]?.pdfPath })
        }
        for index in previews.indices {
            previews[index].selected = previews[index].path == primaryPreviewEntry
        }
        if aiTabOpen {
            previews.append(.init(path: Self.aiTab, title: "AI 对话", selected: showingAI, activity: implicitAI.tabActivity))
        }
        previews += conversationOrder.compactMap { id in
            guard let tab = conversationTabs[id] else { return nil }
            let key = Self.conversationKey(id)
            return .init(path: key, title: tab.title, selected: key == focusedWorkspaceTab, tooltip: tab.title, isConversation: true, activity: tab.controller.tabActivity)
        }
        if aiSettingsTabOpen {
            previews.append(.init(path: Self.aiSettingsTab, title: "AI 设置", selected: showingAISettings))
        }
        if aiHistoryOpen { previews.append(.init(path: Self.aiHistoryTab, title: "AI 会话历史", selected: focusedWorkspaceTab == Self.aiHistoryTab)) }
        previews += relationshipOrder.map { .init(path: $0, title: "会话关系", selected: focusedWorkspaceTab == $0) }
        let compact = prefersCurrentGrid && !(restoringSavedTabs && lastRestoredProject == nil)
        if compact, let id = focusedPDFDockID {
            placeNewTabs(tabs.map { WorkspaceView.sourceTabKey($0.path) } + previews.map(\.key), inDock: id)
        }
        workspace.setPreviewTabs(previews, placingNewTabsIn: compact ? workspace.baseTabLayout.focused : nil,
                                 selection: { [weak self] path in self?.selectPreview(path) },
                                 close: { [weak self] path in self?.closePreview(path) })
        if let pendingBaseSelection, activateWorkspaceTab(pendingBaseSelection) {
            self.pendingBaseSelection = nil
        }
        for path in workspace.additionalDocks.pdfPaths {
            showDockPDF(path, pdf: state.entries[path]?.pdfPath)
        }
        workspace.showAI(showingAI, settings: showingAISettings)
        renderBaseTabs()
        workspace.updateBaseVisibility()
        updatePreviewStatus()
    }

    private func requestBaseSelection(_ key: String) {
        cancelPendingPreviewActivation()
        baseTabInteraction += 1
        if activateWorkspaceTab(key) {
            pendingBaseSelection = nil
        } else {
            if !prefersCurrentGrid { focusedPDFDockID = nil }
            pendingBaseSelection = key
        }
    }

    private func activateWorkspaceTab(_ key: String) -> Bool {
        switch workspace.tabLocation(owning: key) {
        case .base:
            focusedPDFDockID = nil
            return workspace.activateBaseTab(key) != nil
        case .dock:
            selectDockedPreview(key)
            return true
        case nil:
            return false
        }
    }

    private func placeNewTabs(_ keys: [String], inDock id: String) {
        let docks = workspace.additionalDocks
        guard let focused = docks.layoutState?.group(id: id) else { return }
        for key in keys where workspace.tabLocation(owning: key) == nil {
            _ = docks.move(key, to: id, at: nil)
        }
        if docks.selectedPath != focused.active { docks.select(focused.active) }
    }

    private func selectDockedPreview(_ path: String) {
        let dock = workspace.additionalDocks
        guard let group = dock.layoutState?.group(containing: path) else { return }
        baseTabInteraction += 1
        pendingBaseSelection = nil
        focusedPDFDockID = group.id
        if WorkspaceView.sourcePath(forTabKey: path) != nil { workspace.activateDockSourceEditor(group.id) }
        if dock.selectedPath != path || group.active != path { dock.select(path) }
    }

    private func renderBaseTabs() {
        for group in WorkspaceTabGroup.allCases {
            guard let tab = workspace.activeBaseTab(in: group) else {
                workspace.showBaseTab(in: group, view: nil)
                continue
            }
            if let path = WorkspaceView.sourcePath(forTabKey: tab), let file = state.files[path] {
                workspace.showSourceTab(in: group, path: path, text: state.dirty[path] ?? file.content,
                                        wrap: wordWrap, editable: !state.opening && !state.runningAICommand)
            } else if let view = auxiliaryTabView(tab) {
                workspace.showBaseTab(in: group, view: view)
            } else {
                loadBasePDF(group, entry: tab, pdf: state.entries[tab]?.pdfPath)
                workspace.showBaseTab(in: group, view: workspace.pdfPreview(in: group))
            }
        }
        for location in workspace.dockTabLocations {
            guard case let .dock(id) = location, let tab = workspace.activeTab(in: location) else { continue }
            if let path = WorkspaceView.sourcePath(forTabKey: tab), let file = state.files[path] {
                workspace.showDockSourceTab(id, path: path, text: state.dirty[path] ?? file.content,
                                            wrap: wordWrap, editable: !state.opening && !state.runningAICommand)
            } else {
                workspace.showDockTab(id, view: auxiliaryTabView(tab) ?? workspace.additionalDocks.preview(for: tab))
            }
        }
    }

    private func auxiliaryTabView(_ tab: String) -> NSView? {
        if tab == Self.aiTab { return workspace.aiPane }
        if let id = Self.conversationID(for: tab) { return conversationTabs[id]?.view }
        if tab == Self.aiSettingsTab { return aiSettingsPane }
        if tab == Self.aiHistoryTab { return aiHistoryPane }
        if let id = Self.relationshipID(for: tab) { return relationshipGraph(tab, id: id) }
        return nil
    }

    private func loadPrimaryPDF(entry: String?, pdf: String?, force: Bool = false) {
        primaryPreviewEntry = entry
        shownPreviewPath = pdf
        guard let entry, let group = workspace.baseTabLayout.group(owning: entry), workspace.activeBaseTab(in: group) == entry else { return }
        loadBasePDF(group, entry: entry, pdf: pdf, force: force)
    }

    private func loadBasePDF(_ group: WorkspaceTabGroup, entry: String, pdf: String?, force: Bool = false) {
        let preview = workspace.pdfPreview(in: group)
        let previous = basePDFEntries[group]
        let previousFile = basePDFFiles[group]
        let switching = previous != entry || previousFile != pdf
        guard force || switching else { return }
        if switching, let previous, let reading = preview.readingState() {
            previewReadings[previous] = reading
        }
        preview.display(pdf.map { URL(fileURLWithPath: $0) })
        // A same-file refresh is already handled by PDFPreview.display, even after recompilation.
        if switching, pdf != nil, let saved = previewReadings[entry] {
            preview.restoreReadingState(saved)
        }
        wirePDFAnnotations(preview, for: entry)
        basePDFEntries[group] = entry
        basePDFFiles[group] = pdf
        applyPendingPDFFollow(entry, to: preview)
    }

    private func showDockPDF(_ entry: String, pdf: String?, force: Bool = false) {
        guard let preview = workspace.additionalDocks.preview(for: entry) else { return }
        wirePDFAnnotations(preview, for: entry)
        guard force || dockFiles[entry] != pdf else { return }
        preview.display(pdf.map { URL(fileURLWithPath: $0) })
        if dockFiles[entry] == nil, pdf != nil, let reading = previewReadings[entry] {
            preview.restoreReadingState(reading)
        }
        dockFiles[entry] = pdf
        applyPendingPDFFollow(entry, to: preview)
    }

    private func wirePDFAnnotations(_ preview: PDFPreview, for mainPath: String?) {
        preview.appendExport = { [weak self] menu in
            if let mainPath { self?.installExport(menu, entry: mainPath) }
        }
        preview.onAnnotationError = { [weak self] in self?.state.updateStatus($0) }
        preview.onEditPendingAnnotation = { [weak self] id, pin in self?.openPDFAnnotationPin(id, at: pin) }
        preview.onReadingNavigationRequested = { [weak self] in
            guard let self, let mainPath, state.mainPath == mainPath else { return }
            syncTask?.cancel()
        }
        preview.onHorizontalKeyboardScroll = { [weak self] in self?.queueViewPersistence() }
        preview.allowsBidirectionalFollow = { [weak self] in self?.state.followMode == 3 }
        preview.onFollowCaret = mainPath.map { entry in
            { [weak self, weak preview] point in
                guard let preview else { return }
                self?.followPreviewBack(point, entry: entry, preview: preview, viewport: false)
            }
        }
        preview.onFollowViewport = mainPath.map { entry in
            { [weak self, weak preview] point in
                guard let preview else { return }
                self?.followPreviewBack(point, entry: entry, preview: preview, viewport: true)
            }
        }
        preview.onUserInteraction = { [weak self, weak preview] in
            guard let preview else { return }
            self?.cancelPDFMarking(except: preview)
        }
        preview.onActivate = { [weak self, weak preview] action in
            guard let preview, let mainPath else { return }
            self?.activateVisiblePreview(preview, entry: mainPath, action: action)
        }
        preview.annotationDestinations = { [weak self] in
            guard let self else { return [] }
            return annotationDestinations(preferred: documentAnnotationTarget)
        }
        preview.onAnnotationModeChanged = { [weak self, weak preview] enabled in
            guard let self, let preview else { return }
            if enabled {
                cancelSourceMarking()
                cancelAnswerMarking()
                cancelPDFMarking(except: preview)
                markingPDFPreview = preview
            } else if markingPDFPreview === preview {
                markingPDFPreview = nil
            }
        }
        preview.onAnnotateSelection = { [weak self, weak preview] blocks, revision in
            guard let self, let preview, let root = state.entry?.project.root else { return }
            let pdfPath = mainPath.flatMap { self.state.entries[$0]?.pdfPath } ?? shownPreviewPath
            let input = AIAnnotationInput(kind: "pdf", pdfBlocks: blocks, pdfRevision: revision, pdfPath: pdfPath)
            annotationRecipient(preview.capturedDestinationID)?.createAnnotation(input, root: root, anchor: preview,
                                position: preview.annotationAnchor ?? NSRect(x: preview.bounds.midX, y: preview.bounds.midY, width: 60, height: 20))
        }
    }

    private func synchronizeDocumentAnnotationPins() {
        let controller = documentAnnotationTarget
        let stored = storedDocumentAnnotations
        let pins = if controller.projectRoot == state.entry?.project.root && controller.hasLoadedConversation {
            controller.pendingPDFAnnotations
        } else if controller.currentConversationID == nil || controller.currentConversationID == stored?.conversationId {
            stored?.entries.compactMap(\.pdfPin) ?? []
        } else {
            [PDFPendingAnnotation]()
        }
        let sourcePins: [SourceAnnotationTarget]
        if let root = state.entry?.project.root {
            if controller.projectRoot == root && controller.hasLoadedConversation {
                sourcePins = controller.pendingSourceAnnotations
            } else if controller.currentConversationID == nil || controller.currentConversationID == stored?.conversationId {
                sourcePins = storedSourceAnnotationTargets
            } else {
                sourcePins = []
            }
        } else {
            sourcePins = []
        }
        for editor in workspace.sourceEditors { editor.showAnnotationPins(sourcePins) }
        for group in WorkspaceTabGroup.allCases { workspace.pdfPreview(in: group).setPendingAnnotations(pins) }
        for path in workspace.additionalDocks.pdfPaths {
            workspace.additionalDocks.preview(for: path)?.setPendingAnnotations(pins)
        }
    }

    private func readPendingDocumentAnnotations(root: String) {
        storedDocumentAnnotationsRead?.cancel()
        storedDocumentAnnotations = nil
        storedSourceAnnotationTargets = []
        let identity = state.entry?.project.directoryIdentity
        storedDocumentAnnotationsRead = Task { [weak self] in
            var request = BridgeRequest("aiPendingDocumentAnnotations")
            request.root = root
            request.directoryIdentity = identity
            guard let value: AIPendingDocumentAnnotations = try? await Bridge.required(request),
                  !Task.isCancelled, let self, state.entry?.project.root == root else { return }
            storedDocumentAnnotations = value
            storedSourceAnnotationTargets = value.entries.compactMap {
                SourceAnnotationTarget.resolve($0.id, number: $0.number, sources: $0.sources, root: root)
            }
            synchronizeDocumentAnnotationPins()
        }
    }

    private func openSourceAnnotationPin(_ id: String, at pin: NSView) {
        let controller = documentAnnotationTarget
        guard let root = state.entry?.project.root else { return }
        if controller.projectRoot == root, controller.hasLoadedConversation {
            controller.editSourceAnnotation(id, at: pin)
        } else if let stored = storedDocumentAnnotations, let conversation = stored.conversationId,
                  controller.currentConversationID == nil || controller.currentConversationID == conversation,
                  stored.entries.contains(where: { $0.id == id && !$0.sources.isEmpty }) {
            controller.editStoredSourceAnnotation(id, at: pin, root: root, conversation: conversation)
        }
    }

    private func openPDFAnnotationPin(_ id: String, at pin: NSView) {
        let controller = documentAnnotationTarget
        guard let root = state.entry?.project.root else { return }
        if controller.projectRoot == root, controller.hasLoadedConversation {
            controller.editPDFAnnotation(id, at: pin)
        } else if let stored = storedDocumentAnnotations, let conversation = stored.conversationId,
                  controller.currentConversationID == nil || controller.currentConversationID == conversation,
                  stored.entries.contains(where: { $0.id == id && $0.pdfRegion != nil }) {
            controller.editStoredPDFAnnotation(id, at: pin, root: root, conversation: conversation)
        }
    }

    private func cancelPendingPreviewActivation() {
        pendingPreviewActivation = nil
        previewInputSequence &+= 1
    }

    private func activateVisiblePreview(_ preview: PDFPreview, entry: String, takingReadingFocus: Bool = false,
                                        action: PDFPreview.ActivatedAction? = nil) {
        guard !state.opening, preview.window === window, !preview.isHiddenOrHasHiddenAncestor,
              previewForEntry(entry) === preview else { return }
        if takingReadingFocus && focusedAIRevision != nil { preview.focusReading() }
        cancelPendingPreviewActivation()
        if state.building, state.mainPath != entry {
            pendingPreviewActivation = PendingPreviewActivation(preview: preview, entry: entry, projectSession: state.projectSession,
                                                                 pdfGeneration: state.entries[entry]?.pdfGeneration, action: action)
            state.updateStatusMessage("正在编译；完成后切换到所选预览。")
            return
        }
        if !state.building {
            let dock = workspace.additionalDocks
            let isDocked = dock.preview(for: entry) === preview
            let changesFocus = focusedWorkspaceTab != entry
            let changesEntry = state.mainPath != entry
            if changesFocus {
                if isDocked { selectDockedPreview(entry) }
                else { requestBaseSelection(entry) }
            }
            if changesEntry {
                syncTask?.cancel()
                // The pointer reached an already-mounted preview. Keep its document and viewport.
                state.selectEntry(entry, source: false, refreshPreview: false)
            }
            if changesFocus || changesEntry { queueViewPersistence() }
        }
        guard let action else { return }
        let sequence = previewInputSequence, session = state.projectSession, generation = state.entries[entry]?.pdfGeneration
        action(PDFPreview.ActiveInput(isCurrent: { [weak self, weak preview] in
            guard let self, let preview else { return false }
            return previewInputSequence == sequence && state.projectSession == session && !state.opening &&
                state.mainPath == entry && state.entries[entry]?.pdfGeneration == generation &&
                previewForEntry(entry) === preview && preview.window === window && !preview.isHiddenOrHasHiddenAncestor
        }))
    }

    private func schedulePendingPreviewActivation() {
        guard pendingPreviewActivation != nil, !state.opening, !state.building else { return }
        // Workspace can start another queued build before the state callback finishes.
        DispatchQueue.main.async { [weak self] in
            guard let self, !state.opening, !state.building, let pending = pendingPreviewActivation else { return }
            pendingPreviewActivation = nil
            guard pending.projectSession == state.projectSession, let preview = pending.preview else { return }
            let action = state.entries[pending.entry]?.pdfGeneration == pending.pdfGeneration ? pending.action : nil
            activateVisiblePreview(preview, entry: pending.entry, action: action)
        }
    }

    private func cancelPDFMarking(except survivor: PDFPreview? = nil) {
        if let preview = markingPDFPreview, preview !== survivor { preview.endAnnotationMode() }
    }

    private func performAIProjectTool(_ request: AIProjectToolRequest) async throws -> AIProjectToolReply {
        let root = AIProjectToolMailbox.canonicalPath(request.root)
        func validate() throws {
            try Task.checkCancellation()
            guard !state.opening, let project = state.entry?.project,
                  project.matchesDirectory, AIProjectToolMailbox.canonicalPath(project.root) == root else {
                throw BridgeError(message: "项目已切换，操作已停止。")
            }
        }

        try validate()
        switch request.name {
        case .list:
            return .inventory(try state.aiProjectInventory(root: root))
        case .directory, .search:
            if request.name == .search { await workspace.flushMarkdownTable(); try validate() }
            return .success(try await state.inspectAIProject(request, root: root))
        case .read:
            await workspace.flushMarkdownTable()
            try validate()
            return .success(request.path.flatMap { state.aiFile($0)?.text })
        case .replace:
            guard let path = request.path, let relative = request.relative, let expected = request.expected,
                  let start = request.offset, let length = request.length, let replacement = request.replacement,
                  start >= 0, length >= 0, start <= (expected as NSString).length - length else {
                return .failure("源码修改请求不完整。")
            }
            let file: ProjectFile
            if let open = state.aiFile(path) { file = open.file }
            else {
                var read = BridgeRequest("read")
                read.root = root
                read.directoryIdentity = state.entry?.project.directoryIdentity
                read.path = relative
                file = try await Bridge.required(read)
            }
            try validate()
            await workspace.flushMarkdownTable()
            try validate()
            let latest = state.aiFile(path)?.text ?? file.content
            guard file.isEditable, AIProjectToolMailbox.canonicalPath(file.path) == path,
                  latest.utf16.elementsEqual(expected.utf16) else {
                return .failure("源码已改变，请重新读取后再修改。")
            }
            let localFilePath = URL(fileURLWithPath: file.path).standardizedFileURL.path
            let range = NSRange(location: start, length: length)
            guard let updated = workspace.editor.applyAIReplacement(path: localFilePath, expected: expected, range: range,
                                                                      replacement: replacement) else {
                return .failure("编辑器中的源码已改变，或正在输入候选文字。")
            }
            state.retainAIEdit(updated, file: file)
            return .success(updated)
        case .create:
            guard let relative = request.relative, let text = request.content else { return .failure("新建源码请求不完整。") }
            var create = BridgeRequest("aiProjectCreate")
            create.root = root
            create.directoryIdentity = state.entry?.project.directoryIdentity
            create.path = relative
            create.text = text
            let file: ProjectFile = try await Bridge.required(create)
            try validate()
            state.retainAIFile(file)
            return .success(file.relativePath)
        case .save:
            await workspace.flushMarkdownTable()
            try validate()
            return .success(try await state.saveAIProject(from: root))
        case .compile:
            return .success(try await state.compileAIProject(from: root, alternative: request.relative))
        case .shell:
            guard let shell = request.shell else { return .failure("Shell 请求不完整。") }
            await workspace.flushMarkdownTable()
            try validate()
            return .success(try await state.runAIProjectShell(shell, from: root))
        }
    }

    private func publishAICompilePreview(_ path: String, pdf: String) -> Bool {
        hiddenPreviews.remove(path)
        if workspace.additionalDocks.paths.contains(path) {
            workspace.additionalDocks.select(path)
            showDockPDF(path, pdf: pdf, force: true)
        } else {
            requestBaseSelection(path)
            loadPrimaryPDF(entry: path, pdf: pdf, force: true)
        }
        update()
        queueViewPersistence()
        return (previewForEntry(path)?.pageCount ?? 0) > 0
    }

    private func openWorkspaceReference(_ reference: AIReference) {
        guard let project = state.entry?.project else { return }
        if let source = reference.sources.first {
            let file = source.file.replacingOccurrences(of: "\\", with: "/")
            let path = URL(fileURLWithPath: file, relativeTo: URL(fileURLWithPath: project.root + "/")).standardizedFileURL.path
            navigate(path: path, line: source.startLine, column: 1)
            return
        }
        guard let region = reference.pdfBlocks.first else { return }
        let saved = reference.pdfPath.map { URL(fileURLWithPath: $0, relativeTo: URL(fileURLWithPath: project.root + "/")).standardizedFileURL.path }
        let target = saved.flatMap { path in state.entryOrder.first { state.entries[$0]?.pdfPath == path } } ?? state.mainPath
        if let target { selectPreview(target) }
        showPreview()
        previewForEntry(target)?.showAnnotationRegion(region)
    }

    private func previewForEntry(_ path: String?) -> PDFPreview? {
        guard let path else { return nil }
        if let dock = workspace.additionalDocks.preview(for: path) { return dock }
        guard let group = workspace.baseTabLayout.group(owning: path), workspace.activeBaseTab(in: group) == path else { return nil }
        return workspace.pdfPreview(in: group)
    }

    private func dockPreview(_ path: String, to destination: AdditionalPDFDocks.Destination) -> Bool {
        let dock = workspace.additionalDocks
        guard let current = workspace.tabLocation(owning: path) else { return false }
        if case .edge = destination {
            let tabs = workspace.baseTabLayout
            guard tabs.left.tabs.count + tabs.right.tabs.count + dock.paths.count > 1 else { return false }
        }
        if waitForMarkdownEdit({ _ = $0.dockPreview(path, to: destination) }) { return true }
        let source = WorkspaceView.sourcePath(forTabKey: path)
        let previousEditor = source.map { _ in workspace.sourceEditor(in: current) }
        persistView()
        // A split also resizes neighboring papers. Keep their pre-drop centers and scales by entry.
        let readings = previewReadings
        let resizing: Bool
        switch (current, destination) {
        case let (.base(old), .base(next, _, split)): resizing = split || old != next
        case let (.dock(old), .dock(next, _)): resizing = old != next
        default: resizing = true
        }
        switch destination {
        case let .corner(column, top):
            dock.placeCorner(path, column: column, top: top, workspace: workspace)
        case let .local(target, edge):
            dock.splitTab(path, beside: target, edge: edge, workspace: workspace)
        case let .edge(edge):
            dockEdge = edge
            dock.add(path, at: edge)
            workspace.forgetBaseTabs([path])
        case let .dock(id, index):
            guard dock.move(path, to: id, at: index) else { return false }
            workspace.forgetBaseTabs([path])
        case let .base(group, index, split):
            if case .dock = current {
                dock.remove(path)
                dockFiles[path] = nil
            }
            workspace.placeBaseTab(path, in: group, at: index, split: split)
        }
        switch (current, workspace.tabLocation(owning: path)) {
        case (.base, .some(.base)): break
        case (_, let target?):
            if let source, let previousEditor, target != current {
                previousEditor.moveDocument(source, to: workspace.sourceEditor(in: target))
            }
        case (_, nil): break
        }
        if state.entries[path]?.project.isMarkdown == false { hiddenPreviews.remove(path) }
        if let source { selectSource(source) } else { selectPreview(path) }
        if resizing && !readings.isEmpty {
            workspace.layoutSubtreeIfNeeded()
            for group in WorkspaceTabGroup.allCases {
                guard let key = workspace.activeBaseTab(in: group), basePDFEntries[group] == key,
                      let state = readings[key] else { continue }
                workspace.pdfPreview(in: group).restoreAfterTabDrop(state)
            }
            for group in dock.layoutState?.groups ?? [] {
                if let state = readings[group.active] {
                    dock.preview(for: group.active)?.restoreAfterTabDrop(state)
                }
            }
        }
        queueViewPersistence()
        return true
    }

    private func updatePreviewStatus() {
        for group in WorkspaceTabGroup.allCases {
            guard let entry = workspace.activeBaseTab(in: group), let document = state.entries[entry] else { continue }
            let count = workspace.pdfPreview(in: group).pageCount
            if count > 0 { workspace.setPreviewStatus("", in: group) }
            else if document.compilation?.success == false { workspace.setPreviewStatus("编译失败", in: group) }
            else { workspace.setPreviewStatus("等待首次编译", in: group) }
        }
    }

    private var explorerPreferences: ExplorerPreferences? {
        guard let project = state.entry?.project, project.matchesDirectory else { return nil }
        return ExplorerPreferences(root: URL(fileURLWithPath: project.root, isDirectory: true))
    }

    private func setPriority(_ path: String, add: Bool) {
        guard let preferences = explorerPreferences else { return }
        let saved = preferences.loadPriority()
        var next = saved.filter { $0 != path }
        if add, let file = preferences.readableFile(URL(fileURLWithPath: path)) {
            next.append(file.path)
        }
        do {
            try preferences.writePriority(next)
            favorites = next
            workspace.setPriority(next)
        } catch { present(error) }
    }

    private func renameProjectFile(_ path: String) {
        guard !waitForMarkdownEdit({ $0.renameProjectFile(path) }), workspace.canRenameFile?() == true,
              let root = state.entry?.project.root, window.attachedSheet == nil else { return }
        let session = state.projectSession
        let sheet = TeXeedWindow(contentRect: NSRect(x: 0, y: 0, width: 348, height: 126),
                                 styleMask: [.titled], backing: .buffered, defer: false)
        sheet.title = "重命名"
        let name = URL(fileURLWithPath: path).lastPathComponent
        let input = NSTextField(string: name)
        input.setAccessibilityLabel("文件名")
        let error = NSTextField(wrappingLabelWithString: "")
        error.setAccessibilityIdentifier("TeXeed.RenameError")
        error.textColor = .secondaryLabelColor
        let cancel = ActionButton("取消", fire: {})
        let confirm = ActionButton("确定", fire: {})
        for button in [cancel, confirm] {
            button.isBordered = true
            button.bezelStyle = .rounded
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 68).isActive = true
        }
        cancel.keyEquivalent = "\u{1b}"
        confirm.keyEquivalent = "\r"
        let actions = NSStackView(views: [NSView(), cancel, confirm])
        actions.orientation = .horizontal
        actions.alignment = .centerY
        let stack = NSStackView(views: [input, error, actions])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 15, left: 19, bottom: 13, right: 19)
        addPinned(stack, to: sheet.contentView!)
        for row in [input, error, actions] { row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -38).isActive = true }
        error.heightAnchor.constraint(greaterThanOrEqualToConstant: 23).isActive = true
        cancel.fire = { [weak self, weak sheet] in
            guard let self, let sheet else { return }
            window.endSheet(sheet, returnCode: .cancel)
        }
        confirm.fire = { [weak self, weak sheet, weak confirm, weak cancel] in
            guard let self, let sheet, let confirm, let cancel, confirm.isEnabled else { return }
            let proposed = input.stringValue
            confirm.isEnabled = false
            cancel.isEnabled = false
            input.isEditable = false
            error.stringValue = ""
            Task { [weak self, weak sheet] in
                guard let self, let sheet else { return }
                do {
                    let next = try await state.validateProjectFileRename(path, name: proposed)
                    guard window.attachedSheet === sheet else { return }
                    guard state.projectSession == session, state.entry?.project.root == root else {
                        throw BridgeError(message: "当前项目已切换。")
                    }
                    if state.isCompilingForAI || aiControllers.contains(where: \.hasProjectFileRenameConflict) {
                        throw ProjectFileRenameConflict.assistantWorking
                    }
                    if next != URL(fileURLWithPath: path).standardizedFileURL.path {
                        try await performProjectFileRename(path, name: proposed, root: root, session: session)
                    }
                    window.endSheet(sheet, returnCode: .OK)
                } catch ProjectFileRenameConflict.assistantWorking {
                    window.endSheet(sheet, returnCode: .OK)
                    state.updateStatusMessage("AI 正在工作，请完成或停止后再重命名文件。")
                } catch let failure {
                    error.stringValue = failure.localizedDescription
                    input.isEditable = true
                    confirm.isEnabled = true
                    cancel.isEnabled = true
                    _ = sheet.makeFirstResponder(input)
                }
            }
        }
        sheet.initialFirstResponder = input
        window.beginSheet(sheet)
        input.selectText(nil)
        if let editor = input.currentEditor() as? NSTextView {
            let stem = URL(fileURLWithPath: name).deletingPathExtension().lastPathComponent
            editor.setSelectedRange(NSRange(location: 0, length: (stem as NSString).length))
        }
    }

    private func performProjectFileRename(_ path: String, name: String, root: String, session: Int) async throws {
        var preferenceError: Error?
        try await withAIRenameGuards(aiControllers[...], root: root) {
            await self.pendingMarkdownSave?.value
            guard self.state.projectSession == session, self.state.entry?.project.root == root else {
                throw BridgeError(message: "当前项目已切换。")
            }
            try await self.state.renameProjectFile(path, name: name) { previous, next in
                preferenceError = self.rebindRenamedFile(previous, to: next)
            }
        }
        persistView()
        if let preferenceError { state.updateStatus("已重命名，优先显示设置暂未保存。" + preferenceError.localizedDescription) }
    }

    private func withAIRenameGuards(_ controllers: ArraySlice<AIWorkspaceController>, root: String,
                                    operation: () async throws -> Void) async throws {
        guard let controller = controllers.first else { try await operation(); return }
        try await controller.withProjectFileRename(root: root) {
            try await withAIRenameGuards(controllers.dropFirst(), root: root, operation: operation)
        }
    }

    private func rebindRenamedFile(_ previous: String, to next: String) -> Error? {
        syncTask?.cancel()
        invalidateFileCatalog()
        if let origin = workspace.tabLocation(owning: WorkspaceView.sourceTabKey(previous)) {
            workspace.sourceEditor(in: origin).renameSession(previous, to: next)
        } else {
            workspace.editor.renameSession(previous, to: next)
        }
        workspace.renameBaseTab(previous, to: next)
        workspace.additionalDocks.renamePath(previous, to: next)
        workspace.additionalDocks.renamePath(WorkspaceView.sourceTabKey(previous), to: WorkspaceView.sourceTabKey(next))
        if let preview = workspace.additionalDocks.preview(for: next) { wirePDFAnnotations(preview, for: next) }
        if primaryPreviewEntry == previous {
            primaryPreviewEntry = next
            wirePDFAnnotations(workspace.preview, for: next)
        }
        if hiddenPreviews.remove(previous) != nil { hiddenPreviews.insert(next) }
        if let pdf = dockFiles.removeValue(forKey: previous) { dockFiles[next] = pdf }
        if let reading = previewReadings.removeValue(forKey: previous) { previewReadings[next] = reading }
        if let printViewport = closedPrintViewports.removeValue(forKey: previous) { closedPrintViewports[next] = printViewport }
        if lastRestoredProject == previous { lastRestoredProject = next }
        var windowPlacements = defaults.dictionary(forKey: "projectWindowPlacements") ?? [:]
        if let placement = windowPlacements.removeValue(forKey: previous) {
            windowPlacements[next] = placement
            defaults.set(windowPlacements, forKey: "projectWindowPlacements")
        }
        if recents.contains(previous) {
            recents.removeAll { $0 == next }
            recents = recents.map { $0 == previous ? next : $0 }
            saveRecents()
        }
        var views = defaults.dictionary(forKey: "projectViews") ?? [:]
        if views.removeValue(forKey: previous) != nil { defaults.set(views, forKey: "projectViews") }
        guard favorites.contains(previous) else { return nil }
        favorites = favorites.map { $0 == previous ? next : $0 }
        workspace.setPriority(favorites)
        do { try explorerPreferences?.writePriority(favorites) }
        catch { return error }
        return nil
    }

    private func updateRows() {
        guard let project = state.entry?.project else { return }
        let query = workspace.mode == .files
            ? FilenameOrdinalSearch.query(workspace.filterText)
            : workspace.filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        if workspace.mode == .search, !query.isEmpty, let scope = state.searchScope {
            refreshSidebarSearch(SidebarSearch(query: workspace.filterText, scope: scope))
        } else if sidebarSearch != nil { cancelSidebarSearch() }
        let rows: [SidebarRow]
        switch workspace.mode {
        case .files:
            rows = currentFileCatalog().map { fileRows($0, query: query, root: project.root, mainPath: project.mainPath) } ?? []
            sidebarCatalogNeedsDisplay = false
        case .outline:
            let entries = state.index.outline
            var visible: [SidebarRow] = []
            let firstLevel = entries.map(\.level).min() ?? 0
            var hiddenBelow: Int?
            for (position, item) in entries.enumerated() {
                if let level = hiddenBelow, item.level > level { continue }
                hiddenBelow = nil
                let id = "outline-\(position)"
                let hasChildren = position + 1 < entries.count && entries[position + 1].level > item.level
                let open = !collapsed.contains(id)
                visible.append(.init(title: item.title, path: item.path, line: item.line,
                                     indent: max(0, item.level - firstLevel), group: hasChildren ? id : nil,
                                     expanded: open))
                if hasChildren, !open { hiddenBelow = item.level }
            }
            rows = visible
        case .labels: rows = itemRows(state.index.labels + state.index.citations, filter: workspace.filterText)
        case .bookmarks: rows = itemRows(state.index.bookmarks, filter: query)
        case .todos: rows = itemRows(state.index.todos, filter: "")
        case .search:
            rows = searchResults.map { .init(title: $0.title, subtitle: $0.location, path: $0.path, line: $0.line, tooltip: $0.detail) }
        }
        var empty = "暂无条目"
        if workspace.mode == .search && query.isEmpty { empty = "输入文字，在整个项目中查找" }
        if workspace.mode == .files {
            empty = directoryScan != nil ? "正在读取目录…" : query.isEmpty ? "目录为空" : "没有匹配的文件"
        }
        workspace.setRows(rows, empty: empty)
    }

    private func cancelSidebarSearch() {
        searchTask?.cancel()
        searchTask = nil
        sidebarSearch = nil
        searchResults = []
    }

    private func refreshSidebarSearch(_ search: SidebarSearch) {
        guard sidebarSearch != search else { return }
        searchTask?.cancel()
        let sameQuery = sidebarSearch?.scope.mainPath == search.scope.mainPath &&
            sidebarSearch?.query.utf16.elementsEqual(search.query.utf16) == true
        let sourceEdited = sameQuery && sidebarSearch?.scope.revision != search.scope.revision
        if !sameQuery { searchResults = [] }
        sidebarSearch = search
        searchTask = Task { [weak self] in
            do {
                if sourceEdited { try await Task.sleep(for: .milliseconds(250)) }
                guard let self else { return }
                let result = try await state.search(search.query, in: search.scope)
                try Task.checkCancellation()
                guard sidebarSearch == search else { return }
                searchResults = result
                updateRows()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, let self, sidebarSearch == search else { return }
                state.updateStatus("搜索失败")
            }
        }
    }

    private func itemRows(_ entries: [IndexEntry], filter: String) -> [SidebarRow] {
        entries.filter { filter.isEmpty || $0.title.localizedCaseInsensitiveContains(filter) || $0.detail.localizedCaseInsensitiveContains(filter) }
            .map { .init(title: $0.title, subtitle: $0.location, path: $0.path, line: $0.line) }
    }

    private func observeProjectDirectory(_ project: Project?) {
        directoryRefresh?.cancel()
        directoryRefresh = nil
        directoryScan?.worker.cancel()
        directoryScan = nil
        directoryObserver = nil
        sidebarCache = nil
        sidebarCatalogDirty = false
        sidebarCatalogNeedsDisplay = false
        directoryRevision = 0
        pendingFileExpansion = nil
        guard let project else { return }
        let root = project.root
        directoryObserver = ProjectDirectoryObserver(root: root) { [weak self] changes in
            self?.projectDirectoryChanged(changes, in: root)
        }
    }

    private func projectDirectoryChanged(_ changes: ProjectDirectoryObserver.Change, in root: String) {
        guard state.entry?.project.root == root else { return }
        let affectedParents: Set<String>?
        if case let .paths(paths) = changes {
            let base = URL(fileURLWithPath: root, isDirectory: true)
            let catalog = sidebarCache?.catalog
            // FSEvents can report an earlier creation flag again when the same file is edited.
            let changed = paths.filter { path in
                guard let catalog else { return true }
                return catalog.kind(of: path) != ProjectFileCatalog.kind(at: base.appendingPathComponent(path))
            }
            guard !changed.isEmpty else { return }
            affectedParents = Set(changed.map { ($0 as NSString).deletingLastPathComponent })
        } else {
            affectedParents = nil
        }
        invalidateFileCatalog()
        guard workspace.mode == .files, workspace.sidebarVisible else { return }
        if let affectedParents {
            guard affectedParents.contains(where: { $0.isEmpty || workspace.showsExpandedFileDirectory($0) }) else { return }
        }
        directoryRefresh?.cancel()
        directoryRefresh = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) }
            catch { return }
            guard let self else { return }
            directoryRefresh = nil
            guard state.entry?.project.root == root, workspace.mode == .files, workspace.sidebarVisible,
                  sidebarCatalogDirty else { return }
            updateRows()
        }
    }

    private func invalidateFileCatalog() {
        sidebarCatalogDirty = true
        directoryRevision += 1
    }

    private func currentFileCatalog() -> ProjectFileCatalog? {
        guard let project = state.entry?.project else { return nil }
        let previous = sidebarCache.flatMap { $0.root == project.root ? $0 : nil }
        if let previous, !sidebarCatalogDirty, Date().timeIntervalSince(previous.date) < 4 { return previous.catalog }
        guard directoryScan == nil else { return previous?.catalog }
        let request = ProjectFileCatalog.Request(root: project.root, knownFiles: project.files.map(\.relativePath))
        let id = UUID()
        let revision = directoryRevision
        let worker = Task.detached(priority: .userInitiated) { try? ProjectFileCatalog.read(request) }
        directoryScan = (id, worker)
        Task { [weak self] in
            let catalog = await worker.value
            guard let self, directoryScan?.id == id, state.entry?.project.root == request.root else { return }
            directoryScan = nil
            let current = workspace.mode == .files && workspace.sidebarVisible
            if revision != directoryRevision {
                // Keep the displayed snapshot and let a pending watcher debounce start the next scan.
                if current, directoryRefresh == nil { updateRows() }
                return
            }
            guard let catalog else { return }
            sidebarCache = (request.root, Date(), catalog)
            sidebarCatalogDirty = false
            sidebarCatalogNeedsDisplay = true
            if workspace.mode == .files, let pending = pendingFileExpansion,
               FilenameOrdinalSearch.query(workspace.filterText) == pending.query {
                setFileExpansion(pending.expanded, query: pending.query, catalog: catalog)
            }
            pendingFileExpansion = nil
            if current { updateRows() }
        }
        return previous?.catalog
    }

    private func setFileExpansion(_ expanded: Bool, query: String, catalog: ProjectFileCatalog) {
        if query.isEmpty {
            expandedFileDirectories = expanded ? catalog.directories : []
        } else {
            collapsedSearchDirectories = expanded ? [] : catalog.directories
        }
    }

    private func fileRows(_ catalog: ProjectFileCatalog, query: String, root: String, mainPath: String) -> [SidebarRow] {
        let filtering = !query.isEmpty
        var matches = Set<String>()
        var ancestors = Set<String>()
        if filtering {
            let key = FilenameOrdinalSearch.key(query)
            for path in catalog.files {
                let nameStart = path.lastIndex(of: "/").map { path.index(after: $0) } ?? path.startIndex
                guard FilenameOrdinalSearch.matches(path[nameStart...], key: key) else { continue }
                matches.insert(path)
                var parent = (path as NSString).deletingLastPathComponent
                while !parent.isEmpty, ancestors.insert(parent).inserted {
                    parent = (parent as NSString).deletingLastPathComponent
                }
            }
        }
        let base = URL(fileURLWithPath: root, isDirectory: true)
        var rows: [SidebarRow] = []
        func collect(_ parent: String, depth: Int) {
            for directory in catalog.directoriesByParent[parent] ?? [] where !filtering || ancestors.contains(directory) {
                let open = filtering ? !collapsedSearchDirectories.contains(directory) : expandedFileDirectories.contains(directory)
                rows.append(.init(title: (directory as NSString).lastPathComponent, indent: depth,
                                  group: directory, expanded: open, symbol: "folder"))
                if open { collect(directory, depth: depth + 1) }
            }
            for relative in catalog.filesByParent[parent] ?? [] where !filtering || matches.contains(relative) {
                let path = base.appendingPathComponent(relative).path
                let name = (relative as NSString).lastPathComponent
                let main = path == mainPath
                let icon = path.hasSuffix(".bib") ? "books.vertical" : path.hasSuffix(".sty") ? "gearshape" : "doc.text"
                rows.append(.init(title: name + (main ? " · 主文件" : ""), path: path, indent: depth, symbol: icon))
            }
        }
        collect("", depth: 0)
        return rows
    }

    private func choose(_ row: SidebarRow) {
        if let group = row.group {
            if workspace.mode == .files {
                if FilenameOrdinalSearch.query(workspace.filterText).isEmpty {
                    if expandedFileDirectories.remove(group) == nil { expandedFileDirectories.insert(group) }
                } else if collapsedSearchDirectories.remove(group) == nil {
                    collapsedSearchDirectories.insert(group)
                }
            } else if collapsed.remove(group) == nil {
                collapsed.insert(group)
            }
            updateRows()
            return
        }
        guard let path = row.path else { return }
        if let line = row.line {
            if workspace.mode == .outline || workspace.mode == .bookmarks {
                navigateOutline(path: path, line: line)
            } else {
                navigate(path: path, line: line, column: 1, searchResult: workspace.mode == .search)
            }
        } else { selectSource(path, fromProjectFiles: workspace.mode == .files) }
    }

    private func followMarkdownLink(from source: String, target: String) {
        guard let root = state.entry?.project.root else { return }
        if waitForMarkdownEdit({ $0.followMarkdownLink(from: source, target: target) }) { return }
        let parts = target.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        guard let relative = parts.first?.removingPercentEncoding, !relative.contains("\0"),
              !relative.hasPrefix("/"), !relative.hasPrefix("~") else { return }
        let anchor = parts.count == 2 ? parts[1].removingPercentEncoding : nil
        let origin = URL(fileURLWithPath: source)
        let file = relative.isEmpty ? origin : origin.deletingLastPathComponent().appendingPathComponent(relative).standardizedFileURL
        guard ["md", "markdown"].contains(file.pathExtension.lowercased()) else { return }
        let project = URL(fileURLWithPath: root, isDirectory: true).resolvingSymlinksInPath()
        guard file.resolvingSymlinksInPath().pathComponents.starts(with: project.pathComponents) else {
            state.updateStatus("链接指向项目外的文件")
            return
        }
        if file.path == source, workspace.editor.documentPath == source {
            revealMarkdownAnchor(anchor)
            return
        }
        state.selectSource(file.path, willActivateFromProjectFiles: { [weak self] path in
            self?.requestBaseSelection(WorkspaceView.sourceTabKey(path))
        }, didActivate: { [weak self] path in
            guard let self, self.workspace.editor.documentPath == path else { return }
            self.revealMarkdownAnchor(anchor)
        })
    }

    private func revealMarkdownAnchor(_ anchor: String?) {
        let editor = workspace.editor
        editor.focus()
        guard let anchor else { return }
        editor.goToMarkdownAnchor(anchor)
    }

    private func navigateOutline(path: String, line: Int) {
        guard let entry = state.mainPath, let target = previewForEntry(entry),
              state.entry?.current == true, !hiddenPreviews.contains(entry), state.files[path]?.kind != "markdown" else {
            navigate(path: path, line: line, column: 1)
            return
        }
        syncTask?.cancel()
        syncTask = Task { [weak self, weak target] in
            guard let self else { return }
            do {
                let source = SourcePoint(path: path, line: line, column: 1)
                let point = try await state.forward(source, viewport: false)
                try Task.checkCancellation()
                guard state.mainPath == entry else { return }
                if let point, let target {
                    target.show(page: point.page, x: point.x, y: point.y, width: point.width ?? 0, height: point.height ?? 0)
                } else { navigate(path: path, line: line, column: 1) }
            } catch is CancellationError { return }
            catch { navigate(path: path, line: line, column: 1) }
        }
    }

    private func navigate(path: String, line: Int, column: Int, searchResult: Bool = false) {
        if waitForMarkdownEdit({ $0.navigate(path: path, line: line, column: column, searchResult: searchResult) }) { return }
        let full = URL(fileURLWithPath: path).standardizedFileURL.path
        requestBaseSelection(WorkspaceView.sourceTabKey(full))
        state.selectSource(full)
        guard state.activePath == full else { return }
        restoringDocument = true
        workspace.editor.go(toLine: line, column: max(1, column), searchResult: searchResult)
        workspace.editor.focus()
        restoringDocument = false
        workspace.updateCursor(language: language)
    }

    private func selectSource(_ path: String, fromProjectFiles: Bool = false, tabInteraction: Int? = nil) {
        if let tabInteraction, tabInteraction != baseTabInteraction { return }
        if waitForMarkdownEdit({ $0.selectSource(path, fromProjectFiles: fromProjectFiles, tabInteraction: tabInteraction) }) { return }
        if fromProjectFiles {
            state.selectSource(path, willActivateFromProjectFiles: { [weak self] source in
                self?.requestBaseSelection(WorkspaceView.sourceTabKey(source))
            })
            return
        }
        requestBaseSelection(WorkspaceView.sourceTabKey(path))
        state.selectSource(path)
        workspace.editor.focus()
    }

    private func correspondingEntry(_ path: String) -> String? {
        guard let project = state.entry?.project, URL(fileURLWithPath: path).pathExtension.lowercased() == "tex" else { return nil }
        if project.isMarkdown { return path }
        if state.entries[path] != nil { return path }
        if let current = state.entry?.project, current.files.contains(where: { $0.path == path }) { return current.mainPath }
        return state.entryOrder.first(where: { key in
            state.entries[key]?.project.files.contains(where: { $0.path == path }) == true
        }) ?? state.mainPath
    }

    private func showSourcePreview(from path: String) {
        guard !state.opening, let target = correspondingEntry(path), !state.building || state.mainPath == target else { return }
        if state.entry?.project.isMarkdown == true, state.entries[target] == nil {
            if waitForMarkdownEdit({ $0.showSourcePreview(from: path) }) { return }
            persistView()
            state.open(target, buildIfMissing: false) { [weak self] entry in
                guard let self else { return }
                hiddenPreviews.remove(entry)
                requestBaseSelection(entry)
            }
            return
        }
        hiddenPreviews.remove(target)
        if workspace.tabLocation(owning: target) != nil || !state.building {
            selectPreview(target)
        }
        showPreview()
    }

    @objc private func showProjectPreview() {
        if waitForMarkdownEdit({ $0.showProjectPreview() }) { return }
        guard let path = state.projectPath, state.entries[path]?.project.isMarkdown == false, !state.opening else { return }
        guard !state.building || path == state.mainPath else {
            state.updateStatus("正在编译，请等待完成或取消后切换预览。")
            return
        }
        hiddenPreviews.remove(path)
        selectPreview(path)
        queueViewPersistence()
    }

    private func showPreview() {
        guard let main = state.mainPath else { return }
        guard state.entry?.project.isMarkdown != true else {
            state.updateStatus("Markdown 文档在编辑区实时排版。"); return
        }
        hiddenPreviews.remove(main)
        if !workspace.additionalDocks.paths.contains(main) {
            requestBaseSelection(main)
            loadPrimaryPDF(entry: main, pdf: state.entry?.pdfPath)
        }
        update()
    }

    private static let aiTab = "texeed://ai"
    private static let aiSettingsTab = "texeed://ai-settings"
    private static let aiHistoryTab = "texeed://ai-history"
    private static let conversationPrefix = "texeed://ai/"
    private static let relationshipPrefix = "texeed://ai-relationships/"

    private static func conversationKey(_ id: String) -> String { conversationPrefix + id }

    private static func conversationID(for key: String) -> String? {
        guard key.hasPrefix(conversationPrefix) else { return nil }
        return String(key.dropFirst(conversationPrefix.count))
    }

    private static func relationshipID(for key: String) -> String? {
        guard key.hasPrefix(relationshipPrefix), key.count > relationshipPrefix.count else { return nil }
        return String(key.dropFirst(relationshipPrefix.count))
    }

    private func selectPreview(_ path: String) {
        cancelPendingPreviewActivation()
        if waitForMarkdownEdit({ $0.selectPreview(path) }) { return }
        if path == Self.aiTab { requestBaseSelection(path); update(); return }
        if let id = Self.conversationID(for: path) { openAIConversation(id, focusTabHeader: true); return }
        if path == Self.aiSettingsTab { aiSettings(); return }
        if path == Self.aiHistoryTab { showAIHistory(fromHeader: true); return }
        if relationshipOrder.contains(path) {
            relationshipTabs[path]?.activateSnapshot()
            requestBaseSelection(path)
            update()
            workspace.focusBaseTabHeader(path)
            queueViewPersistence()
            return
        }
        if state.building, let preview = previewForEntry(path), !preview.isHiddenOrHasHiddenAncestor {
            activateVisiblePreview(preview, entry: path, takingReadingFocus: true)
            return
        }
        // A rapid tab switch can hide the editor before TextKit delivers its queued viewport or selection notification.
        if state.followMode == 3, !isPDFReadingManually, let editor = followSourceEditor, let source = followSourcePath,
           let start = sourceFollowStart, editor.documentPath == source, state.activePath == source,
           correspondingEntry(source) == path {
            let caretChanged = editor.location != start.caret
            if caretChanged || editor.viewportLocation != start.viewport {
                scheduleSync(manual: false, viewport: !caretChanged, immediately: true)
            }
            followSourceEditor = nil
            followSourcePath = nil
            sourceFollowStart = nil
        }
        let leavingRevision = focusedAIRevision != nil
        persistView()
        if workspace.additionalDocks.paths.contains(path) {
            selectDockedPreview(path)
        } else {
            requestBaseSelection(path)
            loadPrimaryPDF(entry: path, pdf: state.entries[path]?.pdfPath)
        }
        state.selectEntry(path, source: false)
        update()
        if leavingRevision { previewForEntry(path)?.focusReading() }
    }

    private func closePreview(_ path: String) {
        closeWorkspaceTabs([path])
    }

    private func closeWorkspaceTabs(_ tabs: [String]) {
        guard !tabs.isEmpty, !waitForMarkdownEdit({ $0.closeWorkspaceTabs(tabs) }) else { return }
        let keys = Set(tabs)
        let closing = tabs.compactMap(Self.conversationID(for:)).compactMap { conversationTabs[$0]?.controller }
        if waitForConversationSaves(closing + (keys.contains(Self.aiTab) ? [implicitAI] : []), { $0.closeWorkspaceTabs(tabs) }) { return }
        if let pendingPreviewActivation, keys.contains(pendingPreviewActivation.entry) { cancelPendingPreviewActivation() }
        if keys.contains(Self.aiHistoryTab), waitForHistoryEdit({ $0.closeWorkspaceTabs(tabs) }) { return }
        baseTabInteraction += 1
        let priorFocus = focusedWorkspaceTab
        let sourcePaths = Set(keys.compactMap(WorkspaceView.sourcePath(forTabKey:)))
        let pdfPaths = keys.filter { state.entries[$0]?.project.isMarkdown == false }
        for path in pdfPaths {
            if let preview = previewForEntry(path) {
                if let reading = preview.readingState() { previewReadings[path] = reading }
                if let entry = state.entries[path], let pdf = entry.pdfPath,
                   let viewport = preview.capturePrintViewport(for: pdf) {
                    closedPrintViewports[path] = (state.projectSession, pdf, entry.pdfGeneration, viewport)
                }
            }
            dockFiles[path] = nil
        }
        workspace.forgetBaseTabs(keys)
        if pendingBaseSelection.map(keys.contains) == true { pendingBaseSelection = nil }
        if keys.contains(Self.aiTab) { aiTabOpen = false; implicitAI.close() }
        if keys.contains(Self.aiSettingsTab) {
            aiSettingsTabOpen = false
            welcomeAISettingsOpen = false
        }
        if keys.contains(Self.aiHistoryTab) { aiHistoryOpen = false }
        for id in tabs.compactMap(Self.conversationID(for:)) { closeAIConversation(id) }
        for key in relationshipOrder.filter(keys.contains) { removeRelationship(key) }
        state.closeSources(sourcePaths)
        hiddenPreviews.formUnion(pdfPaths)
        let dock = workspace.additionalDocks
        dock.close(keys)
        if let focusedPDFDockID, let active = dock.layoutState?.group(id: focusedPDFDockID)?.active,
           WorkspaceView.sourcePath(forTabKey: active) != nil { workspace.activateDockSourceEditor(focusedPDFDockID) }
        let closedFocusedDock = focusedPDFDockID.map { dock.layoutState?.group(id: $0) == nil } ?? false
        if closedFocusedDock || focusedWorkspaceTab == nil {
            if let fallback = workspace.activeBaseTab(in: .left) ?? workspace.activeBaseTab(in: .right) {
                requestBaseSelection(fallback)
            } else {
                focusedPDFDockID = dock.layoutState?.groups.first?.id
            }
        }
        if state.mainPath.map(pdfPaths.contains) == true,
           let next = (workspace.baseTabLayout.left.tabs + workspace.baseTabLayout.right.tabs + workspace.additionalDocks.paths)
            .first(where: { state.entries[$0]?.project.isMarkdown == false }) {
            state.selectEntry(next, source: false)
        }
        if sourcePaths.contains(where: { state.dirty[$0] != nil }) {
            state.updateStatus("标签已关闭 · 未保存内容仍保留，重新打开可继续编辑")
        } else { update() }
        if priorFocus.map(keys.contains) == true, let root = state.entry?.project.root,
           let id = focusedWorkspaceTab.flatMap(Self.conversationID(for:)) { rememberConversationFocus(id, root: root) }
        queueViewPersistence()
    }

    private func scheduleSync(manual: Bool, viewport: Bool? = nil, immediately: Bool = false) {
        guard manual || !isPDFReadingManually else { return }
        syncTask?.cancel()
        let twoWay = !manual && state.followMode == 3
        guard let path = state.activePath, let main = twoWay ? correspondingEntry(path) : state.mainPath,
              state.activeFile?.kind != "markdown",
              !hiddenPreviews.contains(main), previewForEntry(main) != nil || (twoWay && workspace.tabLocation(owning: main) != nil) else { return }
        let followsViewport = !manual && (viewport ?? (state.followMode == 2))
        let loc = followsViewport ? workspace.editor.viewportLocation : workspace.editor.location
        let pageStart = followsViewport && workspace.editor.isViewportAtStart
        let session = state.projectSession
        let generation = state.entries[main]?.pdfGeneration
        syncTask = Task { [weak self] in
            guard let self else { return }
            do {
                if !manual && !immediately { try await Task.sleep(for: .milliseconds(240)) }
                let source = SourcePoint(path: path, line: loc.line, column: loc.column)
                let point = try await state.forward(source, viewport: twoWay || followsViewport, entry: twoWay ? main : nil)
                try Task.checkCancellation()
                guard state.projectSession == session, state.entries[main]?.pdfGeneration == generation,
                      twoWay ? state.followMode == 3 && workspace.tabLocation(owning: main) != nil :
                        state.mainPath == main && state.activePath == path else { return }
                if let point {
                    if twoWay, let generation {
                        pendingFollowPDF[main] = .init(session: session, generation: generation, point: point,
                                                       centerBounds: !followsViewport, pageStart: pageStart)
                        if let preview = previewForEntry(main) { applyPendingPDFFollow(main, to: preview) }
                    } else {
                        previewForEntry(main)?.show(page: point.page, x: point.x, y: point.y, width: point.width ?? 0, height: point.height ?? 0)
                    }
                } else if manual {
                    state.updateStatus("当前源码没有可用的 SyncTeX 位置")
                }
            } catch is CancellationError {
                return
            } catch {
                if manual { present(error) }
            }
        }
    }

    private func applyPendingPDFFollow(_ entry: String, to preview: PDFPreview) {
        guard preview.pageCount > 0, !preview.isHiddenOrHasHiddenAncestor,
              let saved = pendingFollowPDF.removeValue(forKey: entry), state.followMode == 3,
              saved.session == state.projectSession, let target = state.entries[entry], target.current,
              saved.generation == target.pdfGeneration else { return }
        preview.followSource(saved.point, centerBounds: saved.centerBounds, pageStart: saved.pageStart)
    }

    private func followPreviewBack(_ point: PDFPoint, entry: String, preview: PDFPreview, viewport: Bool) {
        guard state.followMode == 3, !state.opening, let generation = state.entries[entry]?.pdfGeneration,
              previewForEntry(entry) === preview, !preview.isHiddenOrHasHiddenAncestor else { return }
        let session = state.projectSession
        followSourceEditor = nil
        followSourcePath = nil
        sourceFollowStart = nil
        syncTask?.cancel()
        pendingFollowPDF[entry] = nil
        reverseViewportTask?.cancel()
        if !viewport { reverseCaretTask?.cancel() }
        let earlierCaret = viewport ? reverseCaretTask : nil
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                if viewport {
                    try await Task.sleep(for: .milliseconds(120))
                    // A slow click lookup may not overwrite a more recent scroll position.
                    await earlierCaret?.value
                    try Task.checkCancellation()
                }
                guard let hit = try await state.inverse(point, entry: entry) else { return }
                try Task.checkCancellation()
                guard state.followMode == 3, state.projectSession == session,
                      let target = state.entries[entry], target.pdfGeneration == generation,
                      workspace.tabLocation(owning: entry) != nil else { return }
                let path = URL(fileURLWithPath: hit.path, relativeTo: URL(fileURLWithPath: target.project.root + "/")).standardizedFileURL.path
                guard target.project.files.contains(where: { $0.path == path && $0.isEditable && $0.kind != "markdown" }) else { return }
                let source = SourcePoint(path: path, line: hit.line, column: hit.column)
                let destination = SourceFollowTarget(entry: entry, session: session, generation: generation, point: source)
                if viewport { pendingFollowViewport[path] = destination }
                else {
                    pendingFollowViewport[path] = nil
                    pendingFollowCaret[path] = destination
                }
                applyPendingSourceFollow()
            } catch { /* An automatic follow must not interrupt PDF reading. */ }
        }
        if viewport { reverseViewportTask = task }
        else { reverseCaretTask = task }
    }

    private func applyPendingSourceFollow() {
        guard state.followMode == 3 else { return }
        func apply(_ queued: [String: SourceFollowTarget], viewport: Bool) -> [String: SourceFollowTarget] {
            queued.filter { path, target in
                guard state.projectSession == target.session,
                      let entry = state.entries[target.entry], entry.current, entry.pdfGeneration == target.generation,
                      workspace.tabLocation(owning: target.entry) != nil else { return false }
                guard let location = workspace.tabLocation(owning: WorkspaceView.sourceTabKey(path)) else { return true }
                let editor = workspace.sourceEditor(in: location)
                guard editor.followPreview(target.point, viewport: viewport) else { return true }
                if state.activePath == path { workspace.updateCursor(language: language) }
                queueViewPersistence()
                return false
            }
        }
        pendingFollowCaret = apply(pendingFollowCaret, viewport: false)
        pendingFollowViewport = apply(pendingFollowViewport, viewport: true)
    }

    private func inverse(_ point: PDFPoint, entry requested: String? = nil) {
        guard let entry = requested ?? state.mainPath, state.mainPath == entry,
              !state.opening, !state.building, let preview = previewForEntry(entry) else { return }
        let sequence = previewInputSequence, session = state.projectSession, generation = state.entries[entry]?.pdfGeneration
        syncTask?.cancel()
        syncTask = Task { [weak self, weak preview] in
            guard let self, let preview else { return }
            do {
                let source = try await state.inverse(point, entry: entry)
                try Task.checkCancellation()
                guard previewInputSequence == sequence, state.projectSession == session, state.mainPath == entry,
                      state.entries[entry]?.pdfGeneration == generation, !state.opening, !state.building,
                      previewForEntry(entry) === preview, !preview.isHiddenOrHasHiddenAncestor else { return }
                if let source {
                    navigate(path: source.path, line: source.line, column: source.column)
                } else {
                    state.updateStatus("这个 PDF 位置没有对应的源码")
                }
            } catch is CancellationError {
                return
            } catch { if previewInputSequence == sequence && state.projectSession == session { present(error) } }
        }
    }

    private func toggleMarkdown() {
        if waitForMarkdownEdit({ $0.toggleMarkdown() }) { return }
        guard state.activeFile?.kind == "markdown" else { return }
        workspace.toggleSourceMarkdown()
    }

    private func open(_ path: String, separate: Bool = false, restore: Bool = true) {
        cancelPendingPreviewActivation()
        if waitForHistoryEdit({ $0.open(path, separate: separate, restore: restore) }) { return }
        if waitForMarkdownEdit({ $0.open(path, separate: separate, restore: restore) }) { return }
        persistView()
        let cleaned = URL(fileURLWithPath: path).standardizedFileURL.path
        if !separate, state.opensMarkdownInCurrentWorkspace(cleaned) {
            selectSource(cleaned)
            return
        }
        if !separate, let root = state.entry?.project.root, cleaned.hasPrefix(root + "/") {
            let key = WorkspaceView.sourceTabKey(cleaned)
            if state.entries[cleaned] != nil { requestBaseSelection(key) }
            state.open(cleaned) { [weak self] entry in
                self?.requestBaseSelection(WorkspaceView.sourceTabKey(entry))
            }
            return
        }
        if waitForConversationSaves(nil, { $0.open(path, separate: separate, restore: restore) }) { return }
        if restore { recoverDirectoryView(for: cleaned, separate: separate) }
        let previous = restore ? savedView(cleaned) : nil
        let paths = previous?["tabs"] as? [String] ?? []
        var root: String?
        if let savedRoot = previous?["projectRoot"] as? String {
            let preferences = ExplorerPreferences(root: URL(fileURLWithPath: savedRoot, isDirectory: true))
            if preferences.readableFile(URL(fileURLWithPath: cleaned)) != nil { root = savedRoot }
        }
        state.open(cleaned, asSeparate: separate, restoredPaths: paths, rootHint: root)
    }

    @objc private func openPanel() { showOpenPanel(separate: false) }
    @objc private func openSeparate() { showOpenPanel(separate: true) }

    private func showOpenPanel(separate: Bool) {
        let panel = NSOpenPanel()
        panel.title = separate ? "作为独立项目打开" : "打开文档"
        panel.allowedContentTypes = documentTypes
        panel.allowsMultipleSelection = false
        if let path = state.mainPath { panel.directoryURL = URL(fileURLWithPath: path).deletingLastPathComponent() }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let path = panel.url?.path else { return }
            self?.open(path, separate: separate, restore: !separate)
        }
    }

    @objc private func newDocument() {
        let dialog = NSSavePanel()
        dialog.title = "新建文档"
        if let root = state.entry?.project.root { dialog.directoryURL = URL(fileURLWithPath: root, isDirectory: true) }
        dialog.nameFieldStringValue = "未命名.tex"
        dialog.allowedContentTypes = documentTypes
        let kind = DocumentTypePicker()
        kind.addItems(withTitles: ["LaTeX 文档", "Markdown 文档"])
        kind.target = self
        kind.action = #selector(newDocumentTypeChanged(_:))
        kind.panel = dialog
        dialog.accessoryView = kind
        dialog.beginSheetModal(for: window) { [weak self] result in
            guard result == .OK, let url = dialog.url else { return }
            let markdown = ["md", "markdown"].contains(url.pathExtension.lowercased())
            let text = markdown ? "# 未命名\n\n" : "\\documentclass{article}\n\n\\begin{document}\n\n\\end{document}\n"
            do {
                guard !FileManager.default.fileExists(atPath: url.path) else {
                    if markdown { self?.open(url.path); return }
                    throw BridgeError(message: "目标文件已经存在，请使用其他名称。")
                }
                try Data(text.utf8).write(to: url, options: .withoutOverwriting)
                self?.open(url.path)
            } catch { self?.present(error) }
        }
    }

    @objc private func newDocumentTypeChanged(_ sender: DocumentTypePicker) {
        guard let panel = sender.panel else { return }
        let type = sender.indexOfSelectedItem == 0 ? "tex" : "md"
        panel.nameFieldStringValue = (panel.nameFieldStringValue as NSString).deletingPathExtension + "." + type
    }

    private var documentTypes: [UTType] { ["tex", "md", "markdown"].compactMap { UTType(filenameExtension: $0) } }

    private func openExample() {
        do {
            guard let bundled = Bundle.main.resourceURL?.appendingPathComponent("ResearchNote", isDirectory: true),
                  FileManager.default.fileExists(atPath: bundled.appendingPathComponent("main.tex").path)
            else { throw BridgeError(message: "找不到内置示例。") }
            let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent("TeXeed/示例", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let target = directory.appendingPathComponent("ResearchNote", isDirectory: true)
            if !FileManager.default.fileExists(atPath: target.path) { try FileManager.default.copyItem(at: bundled, to: target) }
            open(target.appendingPathComponent("main.tex").path, separate: true)
        } catch { present(error) }
    }

    private func saveRecents() {
        defaults.set(recents, forKey: "recentProjects")
        home.update(recents: recents, dark: dark)
        recentsMenu.removeAllItems()
        for path in recents {
            let item = NSMenuItem(title: URL(fileURLWithPath: path).lastPathComponent + " — " + URL(fileURLWithPath: path).deletingLastPathComponent().lastPathComponent,
                                  action: #selector(openRecent(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = path
            item.toolTip = path
            recentsMenu.addItem(item)
        }
    }

    @objc private func openRecent(_ sender: NSMenuItem) {
        if let path = sender.representedObject as? String { open(path, separate: true) }
    }

    private func restoreSettings() {
        defaults.register(defaults: ["dark": true, "wrap": true, "invert": true, "crop": true, "compressPdfWhitespace": true, "live": true, "follow": 2, "debounce": 1000])
        dark = defaults.bool(forKey: "dark")
        wordWrap = defaults.bool(forKey: "wrap")
        invert = defaults.bool(forKey: "invert")
        crop = defaults.bool(forKey: "crop")
        compressWhitespace = defaults.bool(forKey: "compressPdfWhitespace")
        state.livePreview = defaults.bool(forKey: "live")
        state.followMode = defaults.integer(forKey: "follow")
        state.debounceMs = defaults.integer(forKey: "debounce")
        workspace.applySourceFont(SourceFontPreferences.load(from: defaults))
        recents = defaults.stringArray(forKey: "recentProjects") ?? []
        if let settings = defaults.data(forKey: "bridgeSettings"),
           let decoded = try? JSONDecoder().decode(BridgeSettings.self, from: settings) {
            state.settings = decoded
            if !(1...200).contains(state.settings.autoWidthMaximumCm) { state.settings.autoWidthMaximumCm = 30 }
        }
        saveRecents()
    }

    private func applyTheme() {
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.backgroundColor = Palette(dark: dark).sidebar
        workspace.applyTheme(dark: dark)
        aiHistoryPane.applyAppearance(Palette(dark: dark))
        for tab in conversationTabs.values { tab.view.applyTheme(dark: dark) }
        applyPDFPreviewSettings(width: state.settings.autoWidthMaximumCm, invert: invert, crop: crop, compress: compressWhitespace)
        home.update(recents: recents, dark: dark)
        update()
    }

    private func applyPDFPreviewSettings(width: Double, invert: Bool, crop: Bool, compress: Bool) {
        for preview in [workspace.preview, workspace.pdfPreview(in: .left)] {
            preview.setMaximumAutomaticWidth(width)
            preview.applyAppearance(dark: dark, invert: invert, autoCrop: crop, compress: compress)
        }
        workspace.additionalDocks.applyAppearance(dark: dark, invert: invert, autoCrop: crop, compress: compress, maximumWidth: width)
    }

    private func queueViewPersistence() {
        persistenceTask?.cancel()
        persistenceTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(350))
                self?.persistView()
            } catch { return }
        }
    }

    private func persistView() {
        guard let project = state.entry?.project, !state.opening, lastRestoredProject != nil else { return }
        guard project.matchesDirectory else { return }
        let pos = workspace.editor.location
        var storage = defaults.dictionary(forKey: "projectViews") ?? [:]
        var snapshot: [String: Any] = [
            "sidebar": workspace.mode.rawValue,
            "line": pos.line,
            "column": pos.column,
            "tabs": state.tabs,
            "projectRoot": project.root,
            "mainEntries": state.entryOrder,
            "hiddenPreviews": Array(hiddenPreviews),
            "primaryPreviewOrder": workspace.primaryPreviewOrder,
            "sidebarVisible": workspace.sidebarVisible,
            "dockEdge": String(describing: dockEdge)
        ]
        if let path = state.activePath { snapshot["active"] = path }
        let navigation = workspace.sourceEditors.reduce(into: [String: SourceEditor.NavigationState]()) { positions, editor in
            positions.merge(editor.navigationSnapshot()) { _, latest in latest }
        }
        snapshot["sourceNavigation"] = try? JSONEncoder().encode(navigation.filter { state.files[$0.key]?.isEditable == true })
        snapshot["sidebarWidth"] = workspace.sidebarWidth()
        snapshot["baseSplitLeftFraction"] = workspace.baseSplitLeftFraction
        snapshot["dockFraction"] = workspace.dockFraction()
        snapshot["dockLayout"] = try? JSONEncoder().encode(workspace.additionalDocks.layoutState)
        snapshot["baseTabs"] = try? JSONEncoder().encode(workspace.baseTabLayout)
        snapshot["focusedPDFDock"] = focusedPDFDockID
        for (group, entry) in basePDFEntries where workspace.tabLocation(owning: entry) == .base(group) {
            if let reading = workspace.pdfPreview(in: group).readingState() { previewReadings[entry] = reading }
        }
        for path in workspace.additionalDocks.paths {
            if let reading = workspace.additionalDocks.preview(for: path)?.readingState() { previewReadings[path] = reading }
        }
        snapshot["pdfReadings"] = try? JSONEncoder().encode(previewReadings)
        if let identity = project.directoryIdentity {
            do {
                guard let viewSession, viewSession.identity == identity else { throw CocoaError(.fileReadCorruptFile) }
                guard try viewSession.save(snapshot) else {
                    if !reportedViewConflict {
                        reportedViewConflict = true
                        state.updateStatus("其他窗口已保存布局。本窗口的布局副本已存入 reading-history/conflicts。")
                    }
                    return
                }
            } catch let error as POSIXError where error.code == .EWOULDBLOCK {
                queueViewPersistence()
                return
            } catch {
                if !reportedViewConflict {
                    reportedViewConflict = true
                    state.updateStatus("布局保存失败 · " + error.localizedDescription)
                }
                return
            }
            snapshot["directoryIdentity"] = identity
            storage[identity] = snapshot
        }
        if let path = state.projectPath, lastRestoredWindowSession == state.projectSession {
            let placement = window.projectWindowPlacement
            var windowPlacements = defaults.dictionary(forKey: "projectWindowPlacements") ?? [:]
            let previousRecord = windowPlacements[path] as? [String: Any]
            if previousRecord.flatMap(ProjectWindowPlacement.init(record:)) != placement {
                windowPlacements[path] = placement.record
                defaults.set(windowPlacements, forKey: "projectWindowPlacements")
            }
        }
        for path in state.entryOrder { storage[path] = snapshot }
        defaults.set(storage, forKey: "projectViews")
    }

    private func recoverDirectoryView(for path: String, separate: Bool) {
        var storage = defaults.dictionary(forKey: "projectViews") ?? [:]
        let old = storage[path] as? [String: Any]
        var root = (path as NSString).deletingLastPathComponent
        if !separate, let parent = old?["projectRoot"] as? String, path.hasPrefix(parent + "/") { root = parent }
        guard let identity = ProjectDirectoryView.identity(root) else { return }
        openingView = try? ProjectViewSession(identity: identity)
        let previous = openingView?.original ?? storage[identity] as? [String: Any] ?? storage.values.lazy.compactMap { $0 as? [String: Any] }.first {
            $0["directoryIdentity"] == nil && $0["projectRoot"] as? String == root
        }
        if let previous, let original = previous["projectRoot"] as? String {
            var restored = ProjectDirectoryView.rebase(previous, from: original, to: root)
            if !(restored["mainEntries"] as? [String] ?? []).contains(path) {
                restored["openSource"] = path
                restored["active"] = path
                restored["line"] = 1
                restored["column"] = 1
            }
            storage[path] = restored
        } else if old != nil { storage.removeValue(forKey: path) }
        else { return }
        defaults.set(storage, forKey: "projectViews")
    }

    private func savedView(_ path: String) -> [String: Any]? {
        defaults.dictionary(forKey: "projectViews")?[path] as? [String: Any]
    }

    private func restoredDockLayout(_ view: [String: Any]) -> AdditionalPDFDocks.Layout? {
        guard let data = view["dockLayout"] as? Data,
              let saved = try? JSONDecoder().decode(AdditionalPDFDocks.Layout.self, from: data),
              let preferences = explorerPreferences else { return nil }
        let valid = Set(saved.paths.prefix(16).filter { key in
            if key == Self.aiTab || key == Self.aiSettingsTab || key == Self.aiHistoryTab ||
                Self.conversationID(for: key) != nil || Self.relationshipID(for: key) != nil { return true }
            let path = WorkspaceView.sourcePath(forTabKey: key) ?? key
            return preferences.readableFile(URL(fileURLWithPath: path)) != nil
        })
        var filtered: AdditionalPDFDocks.Layout? = saved
        for key in saved.paths where !valid.contains(key) { filtered = filtered?.removing(key) }
        return filtered
    }

    private func restoreDockLayout(_ layout: AdditionalPDFDocks.Layout, view: [String: Any]) {
        switch view["dockEdge"] as? String {
        case "left": dockEdge = .left
        case "top": dockEdge = .top
        case "bottom": dockEdge = .bottom
        default: dockEdge = .right
        }
        workspace.additionalDocks.restoreLayout(layout, legacyEdge: dockEdge, legacyRatio: view["dockFraction"] as? Double ?? 0.5)
    }

    private func restoreView(_ project: Project, afterLayout: @escaping () -> Void) {
        guard let view = savedView(project.mainPath) else { afterLayout(); return }
        restoringDocument = true
        defer { restoringDocument = false }
        let layout = (view["baseTabs"] as? Data).flatMap { try? JSONDecoder().decode(WorkspaceTabLayout.self, from: $0) }
        workspace.restoreSidebar(visible: view["sidebarVisible"] as? Bool ?? true, width: view["sidebarWidth"] as? Double)
        workspace.restoreBaseSplitLeftFraction(view["baseSplitLeftFraction"] as? Double)
        hiddenPreviews = Set(view["hiddenPreviews"] as? [String] ?? [])
        if let data = view["pdfReadings"] as? Data,
           let saved = try? JSONDecoder().decode([String: PDFReadingState].self, from: data) {
            previewReadings = saved
        } else if let data = view["pdfNavigation"] as? Data,
                  let saved = try? JSONDecoder().decode(PDFReadingState.self, from: data) {
            previewReadings[project.mainPath] = saved
        }
        if let found = previewReadings[project.mainPath] {
            waitForSourceGesture = true
            workspace.preview.restoreReadingState(found)
        }
        let dockTabs = workspace.additionalDocks.paths
        let restoresEmptyBase = !project.isMarkdown && !dockTabs.isEmpty &&
            layout.map { $0.left.tabs.isEmpty && $0.right.tabs.isEmpty } == true
        if restoresEmptyBase && !dockTabs.contains(WorkspaceView.sourceTabKey(project.mainPath)) {
            // A clean project initially loads its main source before the saved tabs are restored.
            state.closeSources([project.mainPath])
        }
        let navigation = (view["sourceNavigation"] as? Data).flatMap {
            try? JSONDecoder().decode([String: SourceEditor.NavigationState].self, from: $0)
        }
        if let navigation {
            for location in WorkspaceTabGroup.allCases.map(WorkspaceTabLocation.base) + workspace.dockTabLocations {
                let paths = Set(workspace.tabs(in: location).compactMap(WorkspaceView.sourcePath(forTabKey:)))
                if !paths.isEmpty {
                    workspace.sourceEditor(in: location).restoreNavigation(navigation.filter { paths.contains($0.key) })
                }
            }
        }
        let tabs = (view["tabs"] as? [String] ?? []).filter { state.files[$0]?.isEditable == true }
        for path in tabs { state.selectSource(path) }
        if !restoresEmptyBase, let path = view["active"] as? String, state.files[path]?.isEditable == true {
            let dockFocus = (view["focusedPDFDock"] as? String).flatMap {
                workspace.additionalDocks.layoutState?.group(id: $0)?.active
            }
            let savedFocus = dockFocus ?? layout.flatMap { $0[$0.focused].active }
            if let savedFocus, WorkspaceView.sourcePath(forTabKey: savedFocus) == nil {
                state.selectSource(path)
            } else if navigation?[path] != nil { selectSource(path) }
            else { navigate(path: path, line: view["line"] as? Int ?? 1, column: view["column"] as? Int ?? 1) }
        }
        if let id = view["focusedPDFDock"] as? String, let active = workspace.additionalDocks.layoutState?.group(id: id)?.active {
            selectDockedPreview(active)
        }
        let generation = baseTabInteraction
        let session = state.projectSession
        state.restoreOtherEntries(view["mainEntries"] as? [String] ?? []) { [weak self] in
            guard let self, state.projectSession == session else { return }
            defer { afterLayout() }
            guard let layout, generation == baseTabInteraction, restoredRoot == project.root else { return }
            workspace.restoreBaseTabLayout(layout)
            if let requested = view["openSource"] as? String, requested == project.mainPath {
                requestBaseSelection(WorkspaceView.sourceTabKey(requested))
                state.selectSource(requested)
            }
            update()
        }
    }

    private func present(_ error: Error) {
        let alert = NSAlert(error: error)
        alert.beginSheetModal(for: window)
    }

    @objc private func aiConversation() {
        guard let root = state.entry?.project.root, !openingNewConversation else { return }
        // Capture the initiating pane before the notebook request yields to another tab click.
        let target = focusedWorkspaceTabLocation ?? .base(.left)
        openingNewConversation = true
        Task { [weak self] in
            guard let self else { return }
            defer { openingNewConversation = false }
            do {
                var request = BridgeRequest("aiNew")
                request.selectedBodyOnly = true
                request.root = root
                request.directoryIdentity = state.entry?.project.directoryIdentity
                request.reuseEmptyConversation = true
                let busy = conversationOrder.filter { id in
                    if self.conversationTabs[id]?.controller.preventsBlankReuse == true { return true }
                    guard let owner = self.workspace.tabLocation(owning: Self.conversationKey(id)) else { return false }
                    return owner != target
                }
                request.excludedConversationIds = busy + Array(retiringConversations.keys)
                let book: AINotebook = try await Bridge.required(request)
                if state.entry?.project.root == root { openAIConversation(book.activeConversationId, snapshot: book, destination: target) }
            } catch { present(error) }
        }
    }

    private func ensureConversationTab(_ id: String, root: String, snapshot: AINotebook? = nil) -> ConversationTab {
        if let existing = conversationTabs[id] { return existing }
        let view = AIWorkspaceView(frame: .zero)
        view.setAccessibilityIdentifier("TeXeed.AIConversation." + id)
        if !dark { view.applyTheme(dark: false) }
        let controller = makeAIController(for: view)
        let tab = ConversationTab(view: view, controller: controller)
        conversationTabs[id] = tab
        conversationOrder.append(id)
        refreshCrossPins()
        controller.show(root: root, selecting: id, snapshot: snapshot, identity: state.entry?.project.directoryIdentity)
        return tab
    }

    private func placeNewAITab(_ key: String, in destination: WorkspaceTabLocation?) {
        if let destination, workspace.tabLocation(owning: key) == nil {
            switch destination {
            case .base(let group):
                workspace.placeBaseTab(key, in: group, at: nil)
            case .dock(let dock):
                _ = workspace.additionalDocks.move(key, to: dock, at: nil)
            }
        }
    }

    private func focusAITabHeader(_ key: String) {
        if case let .dock(dock) = workspace.tabLocation(owning: key) { workspace.additionalDocks.focusTitle(for: key, in: dock) }
        else { workspace.focusBaseTabHeader(key) }
    }

    private func openAIConversation(_ id: String, revealing anchor: AIAnswerAnchor? = nil, owner: String? = nil,
                                    snapshot: AINotebook? = nil, focusWorkspace: Bool = false, preserveSelection: Bool = false,
                                    focusTabHeader: Bool = false, destination: WorkspaceTabLocation? = nil) {
        guard let root = state.entry?.project.root else { return }
        guard retiringConversations[id] == nil else {
            state.updateStatus("该会话正在关闭并保存，请稍后再打开。")
            return
        }
        let tab = ensureConversationTab(id, root: root, snapshot: snapshot)
        if let title = snapshot?.conversations.first(where: { $0.id == id })?.title { conversationTabs[id]?.title = title }
        if snapshot?.activeConversationId == id && conversationFocusWrites[root] == nil { recentConversationID = id }
        else { rememberConversationFocus(id, root: root) }
        let key = Self.conversationKey(id)
        placeNewAITab(key, in: destination)
        requestBaseSelection(key)
        update()
        if focusTabHeader {
            focusAITabHeader(key)
        } else {
            tab.controller.focusConversation(revealing: anchor, owner: owner, focusWorkspace: focusWorkspace, preserveSelection: preserveSelection)
        }
        queueViewPersistence()
    }

    private func rememberConversationFocus(_ id: String, root: String) {
        recentConversationID = id
        let earlier = conversationFocusWrites[root]
        guard earlier?.id != id else { return }
        let token = UUID()
        let task = Task { [weak self] in
            await earlier?.task.value
            guard let self, conversationFocusWrites[root]?.token == token else { return }
            defer { if conversationFocusWrites[root]?.token == token { conversationFocusWrites.removeValue(forKey: root) } }
            do {
                var request = BridgeRequest("aiFocusConversation")
                request.root = root
                request.directoryIdentity = state.entry?.project.directoryIdentity
                request.conversationId = id
                let _: Bool = try await Bridge.required(request)
                if state.entry?.project.root == root && aiHistoryOpen && !aiHistoryPane.isHiddenOrHasHiddenAncestor {
                    aiHistoryPane.refresh()
                }
            } catch {
                if state.entry?.project.root == root && recentConversationID == id { state.updateStatus(error.localizedDescription) }
            }
        }
        conversationFocusWrites[root] = .init(id: id, token: token, task: task)
    }

    private func closeAIConversation(_ id: String) {
        guard let tab = conversationTabs.removeValue(forKey: id) else { return }
        conversationOrder.removeAll { $0 == id }
        for other in conversationTabs.values { other.controller.closeAnswerPopup(in: tab.view) }
        refreshCrossPins()
        if recentConversationID == id { recentConversationID = conversationOrder.last }
        if pendingBaseSelection == Self.conversationKey(id) { pendingBaseSelection = nil }
        tab.controller.close()
        tab.view.removeFromSuperview()
        if tab.controller.hasCleanup {
            retiringConversations[id] = tab.controller
            conversationCleanup[id] = Task { [weak self, controller = tab.controller] in
                await controller.finishCleanup()
                self?.retiringConversations.removeValue(forKey: id)
                self?.conversationCleanup.removeValue(forKey: id)
            }
        }
    }

    private func closeAllAIConversations() {
        for id in conversationOrder { closeAIConversation(id) }
        implicitAI.close()
    }

    private func showRelationships(_ notebook: AINotebook, id: String) {
        guard let root = state.entry?.project.root, notebook.conversations.contains(where: { $0.id == id }) else { return }
        let key = Self.relationshipPrefix + id
        if !relationshipOrder.contains(key) { relationshipOrder.append(key) }
        relationshipTabs[key]?.activateSnapshot()
        let metadata = notebook.conversationRelations
        if let relationshipMetadata {
            if relationshipMetadata != metadata { refreshRelationships(root: root) }
        } else {
            installRelationshipMetadata(metadata)
        }
        requestBaseSelection(key)
        update()
        _ = window.makeFirstResponder(window)
        queueViewPersistence()
    }

    private func relationshipGraph(_ key: String, id: String) -> AIConversationGraph {
        if let graph = relationshipTabs[key] { return graph }
        let graph = AIConversationGraph(conversations: relationshipMetadata ?? [], current: id) { [weak self] conversation in
            self?.openAIConversation(conversation, focusWorkspace: true)
        }
        relationshipTabs[key] = graph
        return graph
    }

    private func refreshRelationships(root: String) {
        guard !relationshipOrder.isEmpty || !conversationTabs.isEmpty || aiTabOpen else { return }
        relationshipRead?.cancel()
        relationshipRead = Task { [weak self] in
            guard let self else { return }
            do {
                let metadata = try await AIConversationRelation.read(root: root, identity: state.entry?.project.directoryIdentity)
                guard !Task.isCancelled, state.entry?.project.root == root else { return }
                let available = Set(metadata.map(\.id))
                let removed = relationshipOrder.filter { Self.relationshipID(for: $0).map(available.contains) != true }
                for key in removed { removeRelationship(key) }
                installRelationshipMetadata(metadata)
                if !removed.isEmpty {
                    update()
                    queueViewPersistence()
                }
            } catch is CancellationError {} catch {
                if !Task.isCancelled, state.entry?.project.root == root {
                    state.updateStatus(error.localizedDescription)
                }
            }
        }
    }

    private func installRelationshipMetadata(_ metadata: [AIConversationRelation]) {
        let changed = relationshipMetadata != metadata
        relationshipMetadata = metadata
        if changed { for graph in relationshipTabs.values { graph.update(metadata) } }
        for tab in conversationTabs.values { tab.view.updateBranchNavigation(metadata) }
        if aiTabOpen { workspace.aiPane.updateBranchNavigation(metadata) }
    }

    private func removeRelationship(_ key: String) {
        relationshipTabs.removeValue(forKey: key)?.removeFromSuperview()
        relationshipOrder.removeAll { $0 == key }
        if pendingBaseSelection == key { pendingBaseSelection = nil }
    }

    private func resetRelationships() {
        relationshipRead?.cancel()
        relationshipRead = nil
        for graph in relationshipTabs.values { graph.removeFromSuperview() }
        relationshipTabs.removeAll()
        relationshipOrder.removeAll()
        relationshipMetadata = nil
        if pendingBaseSelection.flatMap(Self.relationshipID(for:)) != nil { pendingBaseSelection = nil }
    }

    @objc private func aiSettings() {
        if waitForMarkdownEdit({ $0.aiSettings() }) { return }
        if state.entry == nil { welcomeAISettingsOpen = true }
        else {
            aiSettingsTabOpen = true
            requestBaseSelection(Self.aiSettingsTab)
        }
        update()
        aiSettingsPane.open()
    }

    @objc private func openAIHistory() { showAIHistory(fromHeader: false) }

    private func showAIHistory(fromHeader: Bool) {
        guard let root = state.entry?.project.root else { return }
        if waitForMarkdownEdit({ $0.showAIHistory(fromHeader: fromHeader) }) { return }
        aiHistoryOpen = true
        placeNewAITab(Self.aiHistoryTab, in: focusedWorkspaceTabLocation ?? .base(.left))
        // Restoring the tab can synchronously unhide its search field before the header receives focus.
        aiHistoryPane.activatingHeader = fromHeader
        defer { aiHistoryPane.activatingHeader = false }
        requestBaseSelection(Self.aiHistoryTab)
        update()
        aiHistoryPane.show(root: root, identity: state.entry?.project.directoryIdentity)
        if fromHeader { focusAITabHeader(Self.aiHistoryTab) }
        else { aiHistoryPane.focusSearch() }
        queueViewPersistence()
    }

    private var finishingConversationSaves = false
    private func waitForConversationSaves(_ owners: [AIWorkspaceController]? = nil,
                                          _ action: @escaping (AppDelegate) -> Void) -> Bool {
        let dirty = (owners ?? aiControllers).filter(\.needsCloseSave)
        guard !dirty.isEmpty else { return false }
        guard !finishingConversationSaves else { return true }
        finishingConversationSaves = true
        Task { [weak self] in
            guard let self else { return }
            do {
                for owner in dirty { try await owner.saveBeforeClose() }
                finishingConversationSaves = false
                action(self)
            } catch {
                finishingConversationSaves = false
                present(error)
            }
        }
        return true
    }

    private func waitForHistoryEdit(_ action: @escaping (AppDelegate) -> Void) -> Bool {
        guard aiHistoryPane.hasTitleEdit else { return false }
        guard !finishingHistoryEdit else { return true }
        finishingHistoryEdit = true
        Task { [weak self] in
            guard let self else { return }
            defer { finishingHistoryEdit = false }
            do { try await aiHistoryPane.finishEditing(); action(self) }
            catch { present(error) }
        }
        return true
    }

    private func flushAIHistoryWrites(root: String) async throws {
        await conversationFocusWrites[root]?.task.value
        for controller in aiControllers { try await controller.flushForHistory() }
    }

    private func renameAIConversationTab(_ key: String) {
        guard window.attachedSheet == nil, !state.opening,
              let id = Self.conversationID(for: key), let tab = conversationTabs[id],
              let root = state.entry?.project.root else { return }
        let session = state.projectSession
        let controller = tab.controller
        AIFixedPrompt.rename(tab.title, over: window) { [weak self, weak controller] title in
            guard let self, let controller else { return }
            @MainActor func isCurrent() -> Bool {
                self.state.projectSession == session && !self.state.opening && self.state.entry?.project.root == root &&
                    self.conversationTabs[id]?.controller === controller
            }
            do {
                guard isCurrent() else { return }
                try await flushAIHistoryWrites(root: root)
                guard isCurrent() else { return }
                let mutation = try await AIHistoryService.rename(root: root, identity: state.entry?.project.directoryIdentity, id: id, title: title)
                guard isCurrent() else { return }
                applyHistoryMutation(mutation)
                if aiHistoryOpen { aiHistoryPane.refresh() }
            } catch {
                if isCurrent() { state.updateStatusMessage("重命名失败：" + error.localizedDescription) }
                throw error
            }
        }
    }

    private func applyHistoryMutation(_ mutation: AIHistoryMutation) {
        if let renamed = mutation.renamed { conversationTabs[renamed.id]?.title = renamed.title }
        for id in mutation.deletedIds {
            aiRecentStamps.removeValue(forKey: id)
            removeRelationship(Self.relationshipPrefix + id)
        }
        if let root = state.entry?.project.root { refreshRelationships(root: root) }
        update()
        refreshRecentAI()
        queueViewPersistence()
    }

    private func refreshRecentAI() {
        aiRecentRefresh?.cancel()
        guard let root = state.entry?.project.root else { installRecentItems(); return }
        aiRecentRefresh = Task { [weak self] in
            guard let self else { return }
            do {
                let value = try await AIHistoryService.catalog(root: root, identity: state.entry?.project.directoryIdentity, recentOnly: true)
                guard !Task.isCancelled, state.entry?.project.root == root else { return }
                aiRecent = value.recent
                installRecentItems()
            } catch is CancellationError {} catch {
                if state.entry?.project.root == root { installRecentItems() }
            }
        }
    }

    private func installRecentItems() {
        // An active tracking session keeps its original items and selection.
        guard !trackingAIHistoryMenu, displayedAIRecent != aiRecent else { return }
        displayedAIRecent = aiRecent
        while aiHistoryMenu.items.count > 2 { aiHistoryMenu.removeItem(at: 2) }
        let more = NSMenu(title: "其他")
        for (index, entry) in aiRecent.enumerated() {
            let item = NSMenuItem(title: entry.tabTitle, action: #selector(openRecentAIConversation(_:)), keyEquivalent: "")
            if entry.tabTitle.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation || $0.value == 0xFE0F }) {
                // Keep the system menu chrome; only the title's emoji run needs the bundled vector faces.
                item.attributedTitle = AIReadingEmoji.style(entry.tabTitle, attributes: [.font: NSFont.menuFont(ofSize: 0)])
            }
            item.target = self
            item.representedObject = entry.id
            item.toolTip = [entry.title, entry.lastSendCaption.map { "最后发送：" + $0 }].compactMap { $0 }.joined(separator: "\n")
            (index < 5 ? aiHistoryMenu : more).addItem(item)
        }
        let other = NSMenuItem(title: "其他", action: nil, keyEquivalent: "")
        if more.items.isEmpty { other.isEnabled = false } else { other.submenu = more }
        aiHistoryMenu.addItem(other)
        let manage = NSMenuItem(title: "管理 AI 会话历史", action: #selector(openAIHistory), keyEquivalent: "")
        manage.target = self
        aiHistoryMenu.addItem(manage)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === exportMenu {
            menu.removeAllItems()
            for path in state.entryOrder.sorted() { installExport(menu, entry: path, showingPath: true) }
            return
        }
        if let item = menu.items.last, item.action == #selector(exportPDF(_:)),
           let path = (item.representedObject as? String) ?? (item.representedObject as? ExportTarget)?.entry {
            menu.removeItem(item)
            installExport(menu, entry: path)
            if menu.items.last?.action == #selector(exportPDF(_:)), menu.items.last?.representedObject == nil {
                menu.items.last?.representedObject = path
            }
            return
        }
        if let item = menu.items.first(where: { $0.submenu === exportMenu }) {
            item.isEnabled = state.entryOrder.contains { state.entries[$0]?.project.isMarkdown == false }
        }
        if let item = menu.items.first(where: { $0.action == #selector(insertMarkdownTable) }) {
            item.isHidden = language != "Markdown" || !workspace.editor.isPresentingMarkdown || !workspace.editor.isEditable
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard menu === aiHistoryMenu else { return }
        installRecentItems()
        trackingAIHistoryMenu = true
        refreshRecentAI()
    }

    func menuDidClose(_ menu: NSMenu) {
        guard menu === aiHistoryMenu else { return }
        trackingAIHistoryMenu = false
        // Do not mutate the menu during its command dispatch.
        DispatchQueue.main.async { [weak self] in self?.installRecentItems() }
    }

    @objc private func openRecentAIConversation(_ item: NSMenuItem) {
        if let id = item.representedObject as? String { openAIConversation(id, focusWorkspace: true, destination: focusedWorkspaceTabLocation) }
    }

    private var pendingMarkdownSave: Task<Void, Never>?

    private var focusedAIRevision: AIRevisionPanel? {
        AIWorkspaceView.focused(in: window)?.focusedRevisionPanel
    }

    @objc private func save() {
        if let panel = focusedAIRevision { panel.onCommit?() }
        else if workspace.hasPendingMarkdownEdit {
            let path = state.activePath
            let session = state.projectSession
            let previous = pendingMarkdownSave
            pendingMarkdownSave = Task { [weak self] in
                await previous?.value
                guard let self else { return }
                await workspace.flushMarkdownTable()
                if state.projectSession == session, state.activePath == path { state.save() }
            }
        }
        else { state.save() }
    }

    private func waitForMarkdownEdit(_ action: @escaping (AppDelegate) -> Void) -> Bool {
        guard workspace.hasPendingMarkdownEdit else { return false }
        Task { [weak self] in
            guard let self else { return }
            await workspace.flushMarkdownTable()
            action(self)
        }
        return true
    }

    private func closeSource(_ path: String) {
        closeWorkspaceTabs([WorkspaceView.sourceTabKey(path)])
    }

    @objc private func build() { state.build() }
    @objc private func stop() { state.cancelBuild() }
    @objc private func reload() {
        cancelPendingPreviewActivation()
        state.refresh()
    }
    @objc private func sync() { showPreview(); scheduleSync(manual: true) }
    @objc private func nextWorkspaceTab() { _ = switchWorkspaceTab(1, wrapping: true) }
    @objc private func previousWorkspaceTab() { _ = switchWorkspaceTab(-1, wrapping: true) }

    @objc private func closeTab() {
        if let keyWindow = NSApp.keyWindow, keyWindow.accessibilityIdentifier() == AIRevisionHistoryDialog.excerptWindowID {
            keyWindow.performClose(nil)
            return
        }
        if state.entry == nil, welcomeAISettingsOpen { closePreview(Self.aiSettingsTab); return }
        guard let focusedWorkspaceTab else { return }
        if let source = WorkspaceView.sourcePath(forTabKey: focusedWorkspaceTab) { closeSource(source) }
        else { closePreview(focusedWorkspaceTab) }
    }
    @objc private func closeWorkspace() {
        if waitForConversationSaves(nil, { $0.closeWorkspace() }) { return }
        if waitForHistoryEdit({ $0.closeWorkspace() }) { return }
        if waitForMarkdownEdit({ $0.closeWorkspace() }) { return }
        persistView()
        _ = state.closeProject()
    }
    @objc private func find() {
        if let pane = AIWorkspaceView.focused(in: window) { pane.showSearch() }
        else { workspace.editor.find() }
    }
    @objc private func replace() { workspace.editor.find(replacing: true) }
    @objc private func complete() { workspace.editor.complete() }
    @objc private func insertMarkdownTable() { workspace.editor.insertMarkdownTable() }
    @objc private func sourceMode() { if language == "Markdown" { toggleMarkdown() } else { workspace.editor.toggleComments() } }
    @objc private func indent() { workspace.editor.indent() }
    @objc private func outdent() { workspace.editor.indent(outdent: true) }
    @objc private func toggleSidebar() { workspace.toggleSidebar() }
    @objc private func toggleLogs() { workspace.toggleOutput() }
    @objc private func toggleLive() { state.livePreview.toggle(); defaults.set(state.livePreview, forKey: "live") }
    @objc private func toggleWrap() { wordWrap.toggle(); defaults.set(wordWrap, forKey: "wrap"); update() }
    @objc private func toggleFullscreen() {
        window.discardPendingProjectPlacement()
        window.toggleFullScreen(nil)
    }
    @objc private func themeDark() { dark = true; defaults.set(dark, forKey: "dark"); applyTheme() }
    @objc private func themeLight() { dark = false; defaults.set(dark, forKey: "dark"); applyTheme() }

    @objc private func format() {
        guard let path = state.activePath else { return }
        let original = state.activeText
        Task { [weak self] in
            guard let self else { return }
            do {
                let text = try await state.format(original)
                if state.activePath == path, state.activeText == original { workspace.editor.replaceText(text) }
            } catch { present(error) }
        }
    }

    private var outputEntry: String? {
        if let main = state.mainPath, workspace.additionalDocks.selectedPath == main { return main }
        if let tab = focusedBaseTab, state.entries[tab]?.pdfPath != nil { return tab }
        return state.mainPath
    }

    private let exportMenu = NSMenu(title: "导出 PDF")

    // A sheet can outlive a compile, a tab switch or even the entire project.
    private struct ExportTarget: Equatable {
        let session: Int
        let entry: String
        let generation: Int
        let url: URL
        let previous: Bool
        let modified: Date
        let bytes: Int
        let fileID: UInt64
    }

    private func exportTarget(_ entry: String) -> ExportTarget? {
        guard let output = state.entries[entry], !output.project.isMarkdown,
              let path = output.pdfPath,
              let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let modified = attrs[.modificationDate] as? Date,
              let bytes = attrs[.size] as? Int, bytes > 0,
              let fileID = attrs[.systemFileNumber] as? UInt64 else { return nil }
        return ExportTarget(session: state.projectSession, entry: entry, generation: output.pdfGeneration,
                            url: URL(fileURLWithPath: path), previous: output.compilation?.success == false,
                            modified: modified, bytes: bytes, fileID: fileID)
    }

    private func installExport(_ menu: NSMenu, entry: String, showingPath: Bool = false) {
        guard AdditionalPDFDocks.isPDFKey(entry), let project = state.entries[entry]?.project, !project.isMarkdown else { return }
        let target = exportTarget(entry)
        let relative = project.files.first { $0.path == entry }?.relativePath ?? URL(fileURLWithPath: entry).lastPathComponent
        let suffix = target == nil ? "（无 PDF）" : target?.previous == true ? "（上次成功版本）…" : "…"
        let item = NSMenuItem(title: (showingPath ? relative : "导出 PDF") + suffix, action: #selector(exportPDF(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = target
        item.toolTip = "导出 " + relative + suffix
        item.isEnabled = target != nil
        menu.addItem(item)
    }

    private func configureTabExport(_ menu: NSMenu, entry: String) {
        guard AdditionalPDFDocks.isPDFKey(entry) else { return }
        // Tab menus persist across builds. Resolve the current PDF only when opened.
        let marker = NSMenuItem(title: "导出 PDF", action: #selector(exportPDF(_:)), keyEquivalent: "")
        marker.representedObject = entry
        marker.target = self
        menu.addItem(marker)
        menu.delegate = self
    }

    @objc private func exportPDF(_ item: NSMenuItem) {
        guard let target = item.representedObject as? ExportTarget else { return }
        guard exportTarget(target.entry) == target, let project = state.entries[target.entry]?.project else {
            state.updateStatusMessage("编译结果已变化，请重新选择。")
            return
        }
        let source = URL(fileURLWithPath: target.entry)
        let panel = NSSavePanel()
        panel.title = item.toolTip ?? "导出 PDF"
        panel.directoryURL = URL(fileURLWithPath: project.root, isDirectory: true)
        panel.nameFieldStringValue = (project.isolateEntryOutputs ? source.deletingPathExtension().lastPathComponent : project.name) + ".pdf"
        panel.allowedContentTypes = [.pdf]
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let destination = panel.url, let self else { return }
            do {
                guard self.exportTarget(target.entry) == target else {
                    self.state.updateStatusMessage("编译结果已变化，未导出。")
                    return
                }
                if destination.standardizedFileURL != target.url.standardizedFileURL {
                    let data = try Data(contentsOf: target.url)
                    guard self.exportTarget(target.entry) == target else {
                        self.state.updateStatusMessage("编译结果已变化，未导出。")
                        return
                    }
                    try data.write(to: destination, options: .atomic)
                }
                self.state.updateStatus("已导出 PDF" + (target.previous ? "（上次成功版本）" : "") + " · " + destination.lastPathComponent)
            } catch { self.present(error) }
        }
    }

    @objc private func printPDF() {
        guard state.entry != nil, !state.opening else { return }
        let missingPDF = "请先编译生成 PDF，再打印或查看打印预览。"
        var isDirectory: ObjCBool = false
        guard let entry = outputEntry, let output = state.entries[entry], let path = output.pdfPath,
              FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            state.updateStatusMessage(missingPDF)
            return
        }
        if let preview = previewForEntry(entry), preview.pageCount > 0 {
            preview.printDocument()
        } else {
            let closed = hiddenPreviews.contains(entry)
            let saved = closed ? closedPrintViewports[entry] : nil
            let page = closed ? (previewReadings[entry]?.page ?? 1) - 1 : 0
            // A new compilation can reuse the output path with different page geometry.
            let viewport = saved?.session == state.projectSession && saved?.pdfPath == path && saved?.generation == output.pdfGeneration
                ? saved?.viewport : nil
            do {
                try AdvancedPrintWindow.open(url: URL(fileURLWithPath: path),
                                             viewport: viewport ?? PDFPrintViewport(pageIndex: page, visiblePageRect: nil),
                                             owner: window)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                state.updateStatusMessage(missingPDF)
            } catch {
                present(error)
            }
        }
    }

    @objc private func help() {
        let alert = NSAlert()
        alert.messageText = "TeXeed 快捷键"
        alert.informativeText = "⌘O 打开文档\n⌘S 保存并编译\n⌘↩ 编译\n⌘J 定位到 PDF\n⌘＋左键 从 PDF 返回源码\n⌘F 查找\n⌘⇧F 格式化\n⌥Z 自动换行"
        alert.beginSheetModal(for: window)
    }

    @objc private func about() {
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "TeXeed",
            .applicationVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            .version: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        ])
    }

    @objc private func preferences() {
        let project = state.typesettingProject
        let session = state.projectSession
        let draftMainSource = project.flatMap { state.dirty[$0.mainPath] }
        let projectName = project.map { project in
            SettingsPanel.ProjectName(current: project.configuredName ?? "",
                                      folder: URL(fileURLWithPath: project.root).lastPathComponent,
                                      documentTitle: draftMainSource == nil ? project.documentTitle : "") { [weak self] name in
                guard let self else { throw BridgeError(message: "当前项目已关闭。") }
                try await state.saveProjectName(name, session: session)
            }
        }
        let dialog = SettingsPanel(
            settings: state.settings, follow: state.followMode, live: state.livePreview,
            invert: invert, crop: crop, compress: compressWhitespace, debounce: state.debounceMs,
            sourceFont: SourceFontPreferences.load(from: defaults),
            preview: previewForEntry(outputEntry), projectName: projectName
        ) { [weak self] width, invert, crop, compress in
            self?.applyPDFPreviewSettings(width: width, invert: invert, crop: crop, compress: compress)
        }
        dialog.begin(for: window) { [weak self] choice in
            guard let self else { return }
            state.settings = choice.settings
            if state.followMode != choice.follow {
                syncTask?.cancel()
                reverseCaretTask?.cancel()
                reverseViewportTask?.cancel()
                followSourceEditor = nil
                followSourcePath = nil
                sourceFollowStart = nil
                pendingFollowCaret.removeAll()
                pendingFollowViewport.removeAll()
                pendingFollowPDF.removeAll()
            }
            state.followMode = choice.follow
            state.debounceMs = choice.debounce
            CurrencyInput.enabled = choice.replaceCurrencySymbols
            state.livePreview = choice.live
            invert = choice.invert
            crop = choice.crop
            compressWhitespace = choice.compress
            choice.sourceFont.save(to: defaults)
            workspace.applySourceFont(choice.sourceFont)
            defaults.set(try? JSONEncoder().encode(choice.settings), forKey: "bridgeSettings")
            defaults.set(choice.follow, forKey: "follow")
            defaults.set(choice.live, forKey: "live")
            defaults.set(choice.debounce, forKey: "debounce")
            defaults.set(choice.invert, forKey: "invert")
            defaults.set(choice.crop, forKey: "crop")
            defaults.set(choice.compress, forKey: "compressPdfWhitespace")
            applyTheme()
        }
        if let draftMainSource { dialog.readDraftTitle(draftMainSource) }
    }

    private func configureMenu() {
        let bar = NSMenu()
        NSApp.mainMenu = bar
        func menu(_ title: String, mnemonic: String? = nil) -> NSMenu {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            if let mnemonic { item.identifier = NSUserInterfaceItemIdentifier(mnemonic) }
            let list = NSMenu(title: title)
            item.submenu = list
            bar.addItem(item)
            return list
        }
        func add(_ list: NSMenu, _ title: String, _ action: Selector, _ key: String = "", _ flags: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = target ?? self
            item.keyEquivalentModifierMask = flags
            list.addItem(item)
        }
        func responderItem(_ list: NSMenu, _ title: String, _ action: String, _ key: String, _ flags: NSEvent.ModifierFlags = .command) {
            let item = NSMenuItem(title: title, action: Selector(action), keyEquivalent: key)
            item.keyEquivalentModifierMask = flags
            list.addItem(item)
        }
        let appMenu = menu("TeXeed")
        add(appMenu, "关于 TeXeed", #selector(about))
        add(appMenu, "设置…", #selector(preferences), ",")
        appMenu.addItem(.separator())
        add(appMenu, "退出 TeXeed", #selector(NSApplication.terminate(_:)), "q", target: NSApp)
        let files = menu("文件", mnemonic: "f")
        add(files, "新建文档…", #selector(newDocument), "n")
        add(files, "打开文档…", #selector(openPanel), "o")
        add(files, "作为独立项目打开…", #selector(openSeparate), "o", [.command, .shift])
        let recent = NSMenuItem(title: "最近打开", action: nil, keyEquivalent: "")
        recent.submenu = recentsMenu
        files.addItem(recent)
        files.addItem(.separator())
        add(files, "保存并编译", #selector(save), "s")
        add(files, "重新加载项目", #selector(reload))
        exportMenu.delegate = self
        exportMenu.autoenablesItems = false
        files.addItem(withTitle: "导出 PDF", action: nil, keyEquivalent: "").submenu = exportMenu
        files.delegate = self
        add(files, "打印与预览…", #selector(printPDF), "p")
        add(files, "打印与预览…", #selector(printPDF), "p", [.command, .shift])
        files.items.last?.isHidden = true
        files.items.last?.allowsKeyEquivalentWhenHidden = true
        files.addItem(.separator())
        add(files, "关闭当前标签", #selector(closeTab), "w")
        add(files, "关闭项目", #selector(closeWorkspace), "w", [.command, .shift])
        let edit = menu("编辑", mnemonic: "e")
        edit.delegate = self
        responderItem(edit, "撤销", "undo:", "z")
        responderItem(edit, "重做", "redo:", "z", [.command, .shift])
        edit.addItem(.separator())
        responderItem(edit, "剪切", "cut:", "x")
        responderItem(edit, "复制", "copy:", "c")
        responderItem(edit, "粘贴", "paste:", "v")
        responderItem(edit, "全选", "selectAll:", "a")
        edit.addItem(.separator())
        add(edit, "查找", #selector(find), "f")
        add(edit, "替换", #selector(replace), "h", [.command, .option])
        add(edit, "补全", #selector(complete), " ", .control)
        add(edit, "切换注释", #selector(sourceMode), "/")
        add(edit, "插入表格…", #selector(insertMarkdownTable), "t", .control)
        add(edit, "增加缩进", #selector(indent), "]")
        add(edit, "减少缩进", #selector(outdent), "[")
        add(edit, "格式化文档", #selector(format), "f", [.command, .shift])
        let view = menu("视图", mnemonic: "v")
        add(view, "下一个标签", #selector(nextWorkspaceTab), "\t", .control)
        add(view, "上一个标签", #selector(previousWorkspaceTab), "\t", [.control, .shift])
        view.addItem(.separator())
        let themes = NSMenu(title: "主题")
        let themeItem = NSMenuItem(title: "主题", action: nil, keyEquivalent: "")
        themeItem.submenu = themes
        view.addItem(themeItem)
        add(themes, "One Dark Pro Ristretto", #selector(themeDark))
        add(themes, "GitHub Light Default", #selector(themeLight))
        add(view, "自动换行", #selector(toggleWrap), "z", .option)
        add(view, "工作区", #selector(toggleSidebar), "b")
        add(view, "编译输出", #selector(toggleLogs))
        add(view, "全屏", #selector(toggleFullscreen), "f", [.command, .control])
        view.items.last?.toolTip = "全屏时使用屏幕顶部的系统菜单栏，也可按 Option+B 打开排版菜单。"
        let buildMenu = menu("排版", mnemonic: "b")
        add(buildMenu, "编译文档", #selector(build), "\r")
        add(buildMenu, "停止编译", #selector(stop), ".", [.command])
        add(buildMenu, "显示项目主文件预览", #selector(showProjectPreview))
        add(buildMenu, "定位到 PDF", #selector(sync), "j")
        buildMenu.addItem(.separator())
        add(buildMenu, "实时预览", #selector(toggleLive))
        add(buildMenu, "设置…", #selector(preferences))
        let helpMenu = menu("帮助", mnemonic: "h")
        add(helpMenu, "快捷键与使用说明", #selector(help))
        add(helpMenu, "关于 TeXeed", #selector(about))
        let aiMenu = menu("AI", mnemonic: "a")
        add(aiMenu, "AI 对话", #selector(aiConversation))
        add(aiMenu, "AI 设置", #selector(aiSettings))
        aiHistoryMenu = aiMenu
        aiHistoryMenu.delegate = self
        displayedAIRecent = nil
        installRecentItems()
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard !(window.attachedSheet?.windowController is AdvancedPrintWindow) else { return false }
        let project = state.entry?.project
        switch item.action {
        case #selector(toggleWrap): item.state = wordWrap ? .on : .off
        case #selector(toggleFullscreen): item.state = window.styleMask.contains(.fullScreen) ? .on : .off
        case #selector(toggleSidebar):
            item.state = workspace.sidebarVisible ? .on : .off
            return project != nil
        case #selector(toggleLive): item.state = state.livePreview ? .on : .off
        case #selector(themeDark): item.state = dark ? .on : .off
        case #selector(themeLight): item.state = dark ? .off : .on
        case #selector(save):
            if focusedAIRevision != nil { item.title = "完成整理"; return true }
            item.title = language == "Markdown" || project?.isMarkdown == true ? "保存" : "保存并编译"
            return !state.opening && (state.activePath != nil || project?.isMarkdown == false)
        case #selector(insertMarkdownTable):
            return language == "Markdown" && workspace.editor.canInsertMarkdownTable
        case #selector(sourceMode):
            item.title = language == "Markdown" ? workspace.editor.markdownModeActionTitle : "切换注释"
            return state.activePath != nil
        case #selector(stop): return state.building
        case #selector(build), #selector(sync), #selector(showProjectPreview): return project?.isMarkdown == false && !state.opening
        case #selector(printPDF): return project != nil && !state.opening
        case #selector(exportPDF(_:)): return (item.representedObject as? ExportTarget).map { exportTarget($0.entry) == $0 } ?? false
        case #selector(closeTab):
            if NSApp.keyWindow?.accessibilityIdentifier() == AIRevisionHistoryDialog.excerptWindowID {
                item.title = "关闭窗口"
                return true
            }
            item.title = "关闭当前标签"
            return welcomeAISettingsOpen || focusedWorkspaceTab != nil
        case #selector(nextWorkspaceTab), #selector(previousWorkspaceTab):
            return window.attachedSheet == nil && focusedWorkspaceTabLocation.map { workspace.tabs(in: $0).count > 1 } == true
        case #selector(find): return AIWorkspaceView.focused(in: window) != nil || state.activePath != nil
        case #selector(replace), #selector(complete), #selector(indent), #selector(outdent):
            return state.activePath != nil
        case #selector(format): return state.activePath != nil && language == "LaTeX"
        case #selector(aiConversation): return project != nil && !openingNewConversation
        case #selector(openAIHistory), #selector(openRecentAIConversation(_:)): return project != nil
        case #selector(toggleLogs): return project?.isMarkdown == false
        case #selector(reload), #selector(closeWorkspace): return project != nil
        default: break
        }
        return true
    }
}

@MainActor private final class DocumentTypePicker: NSPopUpButton {
    weak var panel: NSSavePanel?
}

@MainActor private final class DropSurface: NSView {
    var onFile: ((URL) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { nil }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        firstFile(sender) == nil ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let url = firstFile(sender) else { return false }
        onFile?(url)
        return true
    }

    private func firstFile(_ sender: NSDraggingInfo) -> URL? {
        let files = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        return files?.first { ["tex", "md", "markdown"].contains($0.pathExtension.lowercased()) }
    }
}
