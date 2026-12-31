import AppKit

@MainActor final class Workspace {
    struct Entry {
        var project: Project
        var pdfPath: String?
        var pdfGeneration = 0
        var syncAvailable = false
        var current = false
        var compilation: Compilation?
    }

    struct SearchScope: Equatable {
        let mainPath: String
        let revision: Int
        let retainedPaths: [String]
    }

    private(set) var entries: [String: Entry] = [:]
    private(set) var entryOrder: [String] = []
    private(set) var mainPath: String?
    // The project identity stays fixed when another compilation entry becomes active.
    private(set) var projectPath: String?
    private(set) var projectSession = 0
    private(set) var tabs: [String] = []
    private(set) var activePath: String?
    private(set) var index = ProjectIndex.empty
    private(set) var dirty: [String: String] = [:]
    private(set) var files: [String: ProjectFile] = [:]
    private var loadedFileOrder: [String] = []
    private(set) var building = false
    private(set) var runningAICommand = false
    private(set) var opening = false
    private(set) var status = "就绪"
    var settings = BridgeSettings() {
        didSet {
            if settings != oldValue {
                syncRevision += 1
                for key in entryOrder { entries[key]?.current = false }
            }
        }
    }
    var livePreview = true {
        didSet {
            guard livePreview != oldValue else { return }
            if livePreview {
                scheduleLiveBuild()
            } else {
                liveTask?.cancel()
                liveTask = nil
                if queuedBuild == .automatic { queuedBuild = nil }
            }
        }
    }
    var followMode = 2
    var debounceMs = 1000
    var onSVG: ((URL) -> Void)?
    var onState: (() -> Void)?
    var onStatusMessage: ((String) -> Void)?
    var onPreview: ((String?) -> Void)?
    var onAICompilePreview: ((String, String) -> Bool)?
    var onError: ((Error) -> Void)?
    var onRenameSaveError: ((Error) async -> Void)?
    private var buildTask: Task<Void, Never>?
    private var compilingBuild = false
    private var aiBuildTask: Task<String, Error>?
    private var loggedEntry: String?
    private var liveTask: Task<Void, Never>?
    private var indexTask: Task<Void, Never>?
    private var openingTask: Task<Void, Never>?
    private var entryRestoreTask: Task<Void, Never>?
    private var syncRevision = 0
    private var sourceSelectionRevision = 0
    private struct SavedProjectName: Decodable {
        let name: String
        let configuredName: String

        func apply(to project: inout Project) {
            project.name = name
            project.configuredName = configuredName
        }
    }
    private var savedProjectName: SavedProjectName?
    private enum BuildRequest { case automatic, explicit }
    private var queuedBuild: BuildRequest?
    private var queuedMarkdownSaves: Set<String> = []

    var entry: Entry? { mainPath.flatMap { entries[$0] } }
    var typesettingProject: Project? {
        guard let projectPath, let project = entries[projectPath]?.project, !project.isMarkdown else { return nil }
        return project
    }
    var isCompilingForAI: Bool { aiBuildTask != nil }
    var previewCompilation: Compilation? { (loggedEntry ?? mainPath).flatMap { entries[$0]?.compilation } }
    var activeFile: ProjectFile? { activePath.flatMap { files[$0] } }
    var activeText: String { activePath.map(text(for:)) ?? "" }

    func text(for path: String) -> String { dirty[path] ?? files[path]?.content ?? "" }

    func saveProjectName(_ name: String, session: Int) async throws {
        guard session == projectSession, !opening, let project = entry?.project else {
            throw BridgeError(message: "当前项目已切换。")
        }
        var request = BridgeRequest("setProjectName", project: project)
        request.text = name
        let result: SavedProjectName = try await Bridge.required(request)
        guard session == projectSession, entry?.project.root == project.root else { return }
        savedProjectName = result
        for path in entryOrder where entries[path]?.project.root == project.root {
            if var entry = entries[path] {
                result.apply(to: &entry.project)
                entries[path] = entry
            }
        }
        onState?()
    }

    func updateStatus(_ text: String) {
        status = text
        onState?()
    }

    // Command feedback can update the status bar without reloading the workspace.
    func updateStatusMessage(_ text: String) {
        status = text
        onStatusMessage?(text)
    }

    func opensMarkdownInCurrentWorkspace(_ path: String) -> Bool {
        guard !building, !opening, let root = entry?.project.root, isMarkdown(path) else { return false }
        return path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    func open(_ path: String, asSeparate separate: Bool = false, restoredPaths: [String] = [], rootHint: String? = nil,
              buildIfMissing: Bool = true, activateEntry: ((String) -> Void)? = nil) {
        guard !building, !opening else { return }
        let path = cleaned(path)
        if !separate, entries[path] != nil {
            selectEntry(path)
            return
        }
        let previous = entry?.project
        let scopedRoot = previous.flatMap { project -> String? in
            guard !separate, !isMarkdown(path),
                  path.hasPrefix(project.root.hasSuffix("/") ? project.root : project.root + "/")
            else { return nil }
            return project.root
        }
        if scopedRoot == nil, !dirty.isEmpty {
            switch confirmLeave() {
            case .cancel: return
            case .save:
                saveAllAndContinue { [weak self] in
                    self?.open(path, asSeparate: separate, restoredPaths: restoredPaths, rootHint: rootHint, buildIfMissing: buildIfMissing, activateEntry: activateEntry)
                }
                return
            case .discard: break
            }
        }
        opening = true
        updateStatus("正在打开文档…")
        openingTask = Task { [weak self] in
            guard let self else { return }
            defer { self.opening = false; self.openingTask = nil; self.onState?() }
            do {
                var request = BridgeRequest("open")
                request.mainPath = path
                request.root = scopedRoot ?? rootHint
                if scopedRoot != nil { request.directoryIdentity = previous?.directoryIdentity }
                request.retainedPaths = Array(restoredPaths.prefix(128))
                request.isolateEntryOutputs = true
                let project: Project = try await Bridge.required(request)
                if scopedRoot == nil {
                    reset()
                    projectPath = project.mainPath
                    projectSession += 1
                }
                installProject(project)
                mainPath = project.mainPath
                loggedEntry = nil
                if !entryOrder.contains(project.mainPath) { entryOrder.append(project.mainPath) }
                index = project.index
                if scopedRoot != nil { activateEntry?(project.mainPath) }
                selectSource(project.mainPath)
                status = project.warnings.first ?? "就绪"
                onPreview?(nil)
                onState?()
                guard !project.isMarkdown else { return }
                var cached = BridgeRequest("cachedPreview", project: project)
                cached.settings = settings
                if let preview: CachedPreview = try await Bridge.optional(cached) {
                    entries[project.mainPath]?.pdfPath = preview.pdfPath
                    entries[project.mainPath]?.syncAvailable = preview.synctexAvailable
                    entries[project.mainPath]?.current = preview.isCurrent != false && dirty.isEmpty
                    onPreview?(preview.pdfPath)
                } else if buildIfMissing && livePreview {
                    // Schedule the initial build once opening has released the workspace.
                    Task { @MainActor [weak self] in self?.build() }
                }
            } catch {
                status = "打开失败"
                onError?(error)
            }
        }
    }

    func refresh() {
        guard let project = entry?.project, !building, !opening else { return }
        if !dirty.isEmpty {
            switch confirmLeave() {
            case .cancel: return
            case .save:
                saveAllAndContinue { [weak self] in self?.refresh() }
                return
            case .discard: break
            }
        }
        syncRevision += 1
        opening = true
        updateStatus("正在重新加载项目…")
        openingTask = Task { [weak self] in
            guard let self else { return }
            defer { self.opening = false; self.openingTask = nil; self.onState?() }
            do {
                var request = BridgeRequest("open", project: project)
                request.retainedPaths = knownFiles(in: project)
                let opened: Project = try await Bridge.required(request)
                dirty.removeAll()
                installProject(opened)
                index = opened.index
                entries[opened.mainPath]?.current = false
                updateStatus("已重新加载")
            } catch {
                updateStatus("重新加载失败")
                onError?(error)
            }
        }
    }

    func restoreOtherEntries(_ paths: [String], onComplete: (() -> Void)? = nil) {
        entryRestoreTask?.cancel()
        guard let main = entry?.project else { onComplete?(); return }
        let prefix = main.root.hasSuffix("/") ? main.root : main.root + "/"
        let wanted = paths.prefix(16).map(cleaned)
            .filter { $0.hasPrefix(prefix) && $0 != main.mainPath && URL(fileURLWithPath: $0).pathExtension.lowercased() == "tex" }
        entryRestoreTask = Task { [weak self] in
            guard let self else { return }
            for path in wanted {
                if Task.isCancelled || entry?.project.root != main.root { return }
                if entries[path] != nil { continue }
                do {
                    var open = BridgeRequest("open")
                    open.mainPath = path
                    open.root = main.root
                    open.directoryIdentity = main.directoryIdentity
                    open.isolateEntryOutputs = true
                    let project: Project = try await Bridge.required(open)
                    guard entry?.project.root == main.root else { return }
                    installProject(project)
                    // Restoring a Markdown tab must leave the TeX preview and build commands usable.
                    if entry?.project.isMarkdown == true {
                        mainPath = project.mainPath
                        index = project.index
                    }
                    if !entryOrder.contains(project.mainPath) { entryOrder.append(project.mainPath) }
                    var cached = BridgeRequest("cachedPreview", project: project)
                    cached.settings = settings
                    if let preview: CachedPreview = try await Bridge.optional(cached) {
                        entries[path]?.pdfPath = preview.pdfPath
                        entries[path]?.syncAvailable = preview.synctexAvailable
                        entries[path]?.current = preview.isCurrent != false && dirty.isEmpty
                    }
                    onState?()
                } catch is CancellationError { return }
                catch { continue }
            }
            if !Task.isCancelled, entry?.project.root == main.root { onComplete?() }
        }
    }

    func selectEntry(_ path: String, source: Bool = true, refreshPreview: Bool = true) {
        guard let target = entries[path], !opening, !building else { return }
        mainPath = path
        loggedEntry = nil
        index = target.project.index
        if source {
            selectSource(path)
        }
        if refreshPreview { onPreview?(target.pdfPath) }
        updateStatus(target.compilation.map { compilationStatus($0, project: target.project) } ?? "就绪")
        scheduleIndex()
    }

    private func showResource(_ file: ProjectFile) {
        let url = URL(fileURLWithPath: file.path)
        if url.pathExtension.lowercased() == "svg", let onSVG { onSVG(url) }
        else { updateStatusMessage("项目资源：\(file.relativePath)") }
    }

    func selectSource(_ rawPath: String, willActivateFromProjectFiles: ((String) -> Void)? = nil,
                      didActivate: ((String) -> Void)? = nil) {
        sourceSelectionRevision += 1
        let path = cleaned(rawPath)
        let fromProjectFiles = willActivateFromProjectFiles != nil
        if let file = files[path] {
            if !file.isEditable {
                if fromProjectFiles { showResource(file) }
                else { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                return
            }
            willActivateFromProjectFiles?(path)
            if !tabs.contains(path) { tabs.append(path) }
            activePath = path
            onState?()
            if activePath == path { didActivate?(path) }
            return
        }
        guard let root = entry?.project.root else { return }
        let session = projectSession
        let revision = sourceSelectionRevision
        Task { [weak self] in
            guard let self else { return }
            @MainActor func isCurrent() -> Bool {
                !opening && projectSession == session && sourceSelectionRevision == revision && entry?.project.root == root
            }
            do {
                var request = BridgeRequest(fromProjectFiles ? "readProjectFileSelection" : "read")
                request.root = root
                request.directoryIdentity = entry?.project.directoryIdentity
                request.path = path
                let file: ProjectFile = try await Bridge.required(request)
                guard isCurrent() else { return }
                if fromProjectFiles && !file.isEditable {
                    showResource(file)
                    return
                }
                rememberFile(file)
                selectSource(file.path, willActivateFromProjectFiles: willActivateFromProjectFiles, didActivate: didActivate)
            } catch {
                guard isCurrent() else { return }
                if fromProjectFiles { updateStatusMessage("无法打开项目文件：\(error.localizedDescription)") }
                else { onError?(error) }
            }
        }
    }

    func closeSources(_ paths: Set<String>) {
        guard !paths.isEmpty else { return }
        let oldIndex = activePath.flatMap(tabs.firstIndex(of:)) ?? 0
        tabs.removeAll { paths.contains($0) }
        if activePath.map(paths.contains) == true {
            activePath = tabs.isEmpty ? nil : tabs[min(oldIndex, tabs.count - 1)]
        }
    }

    private struct FileRenameTarget: Decodable { let path: String }

    func validateProjectFileRename(_ path: String, name: String) async throws -> String {
        guard let project = entry?.project, !opening else {
            throw BridgeError(message: "当前项目已切换。")
        }
        let request = projectFileRenameRequest("validateProjectFileRename", project: project, path: path, name: name)
        let result: FileRenameTarget = try await Bridge.required(request)
        return cleaned(result.path)
    }

    private func projectFileRenameRequest(_ command: String, project: Project, path: String, name: String) -> BridgeRequest {
        var request = BridgeRequest(command, project: project)
        request.path = cleaned(path)
        request.text = name
        request.retainedPaths = entryOrder
        return request
    }

    func renameProjectFile(_ path: String, name: String, migratingUI: (String, String) -> Void) async throws {
        guard let project = entry?.project, !opening else { throw BridgeError(message: "当前项目已切换。") }
        guard !isCompilingForAI else { throw ProjectFileRenameConflict.assistantWorking }
        let previous = cleaned(path)
        opening = true
        liveTask?.cancel()
        liveTask = nil
        queuedBuild = nil
        indexTask?.cancel()
        entryRestoreTask?.cancel()
        updateStatus("正在重命名文件…")
        defer {
            opening = false
            onState?()
            drainBuildRequests()
            if dirty.keys.contains(where: { !isMarkdown($0) }) { scheduleLiveBuild() }
        }

        // A build can still be committing its source snapshot. Cancel only the engine phase.
        if let running = buildTask {
            if compilingBuild { running.cancel() }
            await running.value
        }

        let request = projectFileRenameRequest("renameProjectFile", project: project, path: previous, name: name)
        do {
            let result: FileRenameTarget = try await Bridge.required(request)
            let next = cleaned(result.path)
            if next != previous {
                migrateRenamedFile(previous, to: next, root: project.root)
                migratingUI(previous, next)
            }
            status = "已重命名：" + URL(fileURLWithPath: next).lastPathComponent
        } catch {
            status = "重命名失败"
            throw error
        }
        scheduleIndex()
    }

    private func migrateRenamedFile(_ previous: String, to next: String, root: String) {
        let name = URL(fileURLWithPath: next).lastPathComponent
        let prefix = root.hasSuffix("/") ? root : root + "/"
        let relative = String(next.dropFirst(prefix.count))
        func path(_ value: String) -> String { value == previous ? next : value }
        func file(_ value: ProjectFile) -> ProjectFile {
            guard value.path == previous else { return value }
            let kind: String
            if value.kind == "markdown" || isMarkdown(next) {
                switch URL(fileURLWithPath: next).pathExtension.lowercased() {
                case "md", "markdown": kind = "markdown"
                case "tex", "ltx": kind = "tex"
                case "bib": kind = "bibliography"
                default: kind = "style"
                }
            } else { kind = value.kind }
            return ProjectFile(path: next, relativePath: relative, kind: kind, content: value.content, name: name, isEditable: kind != "asset")
        }
        func items(_ values: [IndexEntry]) -> [IndexEntry] {
            values.map { value in
                guard value.path == previous else { return value }
                return IndexEntry(title: value.title, path: next, line: value.line, detail: value.detail,
                                  level: value.level, location: "\(name):\(value.line)")
            }
        }
        func renamedIndex(_ value: ProjectIndex) -> ProjectIndex {
            ProjectIndex(outline: items(value.outline), labels: items(value.labels), citations: items(value.citations),
                         todos: items(value.todos), bookmarks: items(value.bookmarks))
        }

        syncRevision += 1
        for key in entryOrder {
            guard var value = entries.removeValue(forKey: key) else { continue }
            let old = value.project
            value.project = Project(root: old.root, directoryIdentity: old.directoryIdentity, mainPath: path(old.mainPath),
                                    name: old.name,
                                    configuredName: old.configuredName,
                                    documentTitle: old.documentTitle, isMarkdown: old.isMarkdown, isolateEntryOutputs: old.isolateEntryOutputs,
                                    warnings: old.warnings, files: old.files.map(file), index: renamedIndex(old.index))
            value.current = false
            entries[path(key)] = value
        }
        if let saved = files.removeValue(forKey: previous) { files[next] = file(saved) }
        loadedFileOrder = loadedFileOrder.map(path)
        if let draft = dirty.removeValue(forKey: previous) { dirty[next] = draft }
        if queuedMarkdownSaves.remove(previous) != nil { queuedMarkdownSaves.insert(next) }
        mainPath = mainPath.map(path)
        projectPath = projectPath.map(path)
        loggedEntry = loggedEntry.map(path)
        activePath = activePath.map(path)
        entryOrder = entryOrder.map(path)
        tabs = tabs.map(path)
        index = renamedIndex(index)
    }

    func edit(_ content: String) {
        guard let path = activePath else { return }
        applyEdit(content, at: path)
    }

    func edit(_ content: String, for path: String) {
        guard tabs.contains(path) else { return }
        applyEdit(content, at: path)
    }

    func aiFile(_ canonicalPath: String) -> (file: ProjectFile, text: String)? {
        guard let project = entry?.project else { return nil }
        let root = AIProjectToolMailbox.canonicalPath(project.root)
        guard canonicalPath.hasPrefix(root.hasSuffix("/") ? root : root + "/") else { return nil }
        if let file = files[canonicalPath], file.isEditable { return (file, dirty[file.path] ?? file.content) }
        guard let (path, file) = files.first(where: { $0.value.isEditable && AIProjectToolMailbox.canonicalPath($0.key) == canonicalPath }) else { return nil }
        return (file, dirty[path] ?? file.content)
    }

    func retainAIFile(_ file: ProjectFile) {
        let path = cleaned(file.path)
        if files[path] == nil || files[path]?.isEditable == false { rememberFile(file) }
        if !tabs.contains(path) { tabs.append(path) }
        onState?()
        scheduleIndex()
    }

    func retainAIEdit(_ content: String, file: ProjectFile) {
        let path = cleaned(file.path)
        if files[path] == nil || files[path]?.isEditable == false { rememberFile(file) }
        if !tabs.contains(path) { tabs.append(path) }
        if path != activePath || !(dirty[path] ?? files[path]?.content ?? file.content).utf16.elementsEqual(content.utf16) {
            applyEdit(content, at: path)
        } else { onState?() }
    }

    func aiProjectInventory(root: String) throws -> AIProjectInventory {
        guard !opening, let project = entry?.project,
              AIProjectToolMailbox.canonicalPath(project.root) == root else {
            throw BridgeError(message: "项目已切换，操作已停止。")
        }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        let main = AIProjectToolMailbox.canonicalPath(project.mainPath)
        guard main.hasPrefix(prefix) else { throw BridgeError(message: "主文件已不属于当前项目。") }
        return .init(mainFile: String(main.dropFirst(prefix.count)), engine: settings.engine,
                     warnings: Array(project.warnings.prefix(40)), knownFiles: knownAIProjectFiles(in: project, prefix: prefix))
    }

    private func knownAIProjectFiles(in project: Project, prefix: String) -> [String] {
        var seen: Set<String> = []
        let loaded = project.files + tabs.compactMap { files[$0] }
        return loaded.compactMap { file in
            guard file.isEditable, AIProjectToolMailbox.canonicalPath(file.path).hasPrefix(prefix),
                  seen.insert(file.relativePath).inserted else { return nil }
            return file.relativePath
        }
    }

    func inspectAIProject(_ operation: AIProjectToolRequest, root: String) async throws -> String {
        guard !opening, let project = entry?.project,
              AIProjectToolMailbox.canonicalPath(project.root) == root else {
            throw BridgeError(message: "项目已切换，操作已停止。")
        }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        var request = BridgeRequest("aiProjectInspect", project: project)
        request.projectToolOperation = operation.name.rawValue
        request.retainedPaths = knownAIProjectFiles(in: project, prefix: prefix)
        switch operation.name {
        case .directory:
            request.path = operation.relative
            request.projectToolDepth = operation.depth
            request.projectToolOffset = operation.pageOffset
        case .search:
            request.query = operation.query
            request.contents = [:]
            for (path, content) in dirty where AIProjectToolMailbox.canonicalPath(path).hasPrefix(prefix) {
                if let file = files[path] { request.contents?[file.relativePath] = content }
            }
        default:
            throw BridgeError(message: "未知的项目检查操作。")
        }
        let result: String = try await Bridge.required(request)
        try Task.checkCancellation()
        guard !opening, entry?.project.mainPath == project.mainPath else {
            throw BridgeError(message: "项目已切换，操作已停止。")
        }
        return result
    }

    func saveAIProject(from expectedRoot: String) async throws -> String {
        let startingEntry = mainPath
        func current() -> Project? {
            guard !opening, mainPath == startingEntry, let project = entry?.project,
                  AIProjectToolMailbox.canonicalPath(project.root) == expectedRoot else { return nil }
            return project
        }
        while building {
            guard current() != nil else { throw BridgeError(message: "工作区已经切换。") }
            try await Task.sleep(for: .milliseconds(60))
        }
        try Task.checkCancellation()
        guard let project = current() else { throw BridgeError(message: "工作区已经切换。") }
        liveTask?.cancel()
        liveTask = nil
        let prefix = expectedRoot.hasSuffix("/") ? expectedRoot : expectedRoot + "/"
        let snapshot = dirty.filter { AIProjectToolMailbox.canonicalPath($0.key).hasPrefix(prefix) }
        if snapshot.isEmpty { return "已保存项目修改。" }
        building = true
        updateStatus("正在保存项目修改…")
        defer { finishBuild() }
        do {
            _ = try await write(snapshot, project: project)
            let isDirty = dirty.keys.contains { AIProjectToolMailbox.canonicalPath($0).hasPrefix(prefix) }
            let message = isDirty ? "已保存先前的修改，仍有新编辑。" : "已保存项目修改。"
            updateStatus(message)
            return message
        } catch {
            updateStatus("保存失败")
            throw error
        }
    }

    func runAIProjectShell(_ shell: AIProjectShellRequest, from expectedRoot: String) async throws -> String {
        let entryPath = mainPath, session = projectSession
        func current() -> Project? {
            guard !opening, session == projectSession, mainPath == entryPath, let project = entry?.project,
                  AIProjectToolMailbox.canonicalPath(project.root) == expectedRoot else { return nil }
            return project
        }

        while building {
            guard current() != nil else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(50))
        }
        try Task.checkCancellation()
        guard let project = current() else { throw CancellationError() }
        liveTask?.cancel()
        liveTask = nil
        building = true
        runningAICommand = true
        updateStatus("正在准备 PowerShell 命令…")
        defer {
            runningAICommand = false
            finishBuild()
        }

        let prefix = expectedRoot.hasSuffix("/") ? expectedRoot : expectedRoot + "/"
        func pending() -> [String: String] { dirty.filter { AIProjectToolMailbox.canonicalPath($0.key).hasPrefix(prefix) } }
        _ = try await write(pending(), project: project)
        try Task.checkCancellation()
        guard pending().isEmpty, current() != nil else { throw BridgeError(message: "当前项目源码尚未安全保存，Shell 未执行。") }

        var request = BridgeRequest("aiProjectRunShell", project: project)
        request.root = project.root
        request.projectShell = shell
        updateStatus("正在执行 PowerShell 命令…")
        let result: Result<String, Error>
        do { result = .success(try await Bridge.required(request)) }
        catch { result = .failure(error) }

        // A failing or stopped command may still have written files. Finish the owned
        // project's refresh, but never reload a different entry into the current workspace.
        let refreshed = await Task { @MainActor in
            guard let project = current() else { return true }
            do {
                var open = BridgeRequest("open", project: project)
                open.retainedPaths = knownFiles(in: project)
                let updated: Project = try await Bridge.required(open)
                guard current() != nil else { return true }
                installProject(updated)
                index = updated.index
                let missing = Set(loadedFileOrder.filter { path in
                    AIProjectToolMailbox.canonicalPath(path).hasPrefix(prefix) && dirty[path] == nil &&
                        !FileManager.default.fileExists(atPath: path)
                })
                if !missing.isEmpty {
                    for path in missing { files[path] = nil }
                    loadedFileOrder.removeAll(where: missing.contains)
                    tabs.removeAll(where: missing.contains)
                    if let activePath, missing.contains(activePath) { self.activePath = tabs.first }
                }
                for path in entryOrder { entries[path]?.current = false }
                updateStatus("已重新加载项目文件")
                return true
            } catch {
                if current() != nil { updateStatus("重新加载失败") }
                return false
            }
        }.value
        try Task.checkCancellation()
        let output = try result.get()
        return refreshed ? output : output + "\n编辑器未能重新加载项目文件，请先核对磁盘和源码缓冲再继续。"
    }

    func compileAIProject(from expectedRoot: String, alternative: String?) async throws -> String {
        let startingEntry = mainPath
        func currentProject() -> Project? {
            guard !opening, mainPath == startingEntry, let project = entry?.project,
                  AIProjectToolMailbox.canonicalPath(project.root) == expectedRoot else { return nil }
            return project
        }
        while building {
            guard currentProject() != nil else { throw BridgeError(message: "工作区已经切换。") }
            try await Task.sleep(for: .milliseconds(60))
        }
        try Task.checkCancellation()
        guard let project = currentProject() else { throw BridgeError(message: "工作区已经切换。") }
        guard !project.isMarkdown else {
            return "当前工作区的主文件是 Markdown。用 save_project 保存，TeX 文件可另作主文件打开。"
        }
        liveTask?.cancel()
        liveTask = nil
        building = true
        syncRevision += 1
        updateStatus("正在排版，仍可继续编辑…")
        let task = Task {
            let prefix = expectedRoot.hasSuffix("/") ? expectedRoot : expectedRoot + "/"
            let snapshot = dirty.filter { !isMarkdown($0.key) && AIProjectToolMailbox.canonicalPath($0.key).hasPrefix(prefix) }
            do {
                let saved = try await write(snapshot, project: project)
                try Task.checkCancellation()
                guard dirty.keys.allSatisfy(isMarkdown) else {
                    updateStatus("保存期间仍有新编辑，请重新编译")
                    return "编译未执行，保存期间有新的源码编辑，请确认后重试。"
                }
                let target: Project
                if let alternative {
                    var request = BridgeRequest("open", project: saved)
                    request.aiCompileEntry = alternative
                    target = try await Bridge.required(request)
                } else { target = saved }
                if entries[target.mainPath] == nil {
                    installProject(target)
                    entryOrder.append(target.mainPath)
                }
                entries[target.mainPath]?.current = false
                let (result, current) = try await compileSavedProject(target, aiEntry: alternative, requireCurrent: true)
                let published = result.success && current && result.pdfPath.map {
                    onAICompilePreview?(target.mainPath, $0) == true
                } == true
                if result.success && !published {
                    updateStatus("编译结果已过期或未发布，请重新编译")
                } else { updateStatus(compilationStatus(result, project: target)) }
                return AICompileReport.format(result: result, target: target, main: project,
                                              current: current, published: published,
                                              preview: entries[target.mainPath]?.pdfPath)
            } catch is CancellationError {
                updateStatus("编译已取消")
                throw CancellationError()
            } catch {
                updateStatus("编译失败")
                throw error
            }
        }
        aiBuildTask = task
        defer { aiBuildTask = nil; finishBuild() }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func applyEdit(_ content: String, at path: String) {
        guard !opening, let file = files[path], file.isEditable else { return }
        dirty[path] = content.utf16.elementsEqual(file.content.utf16) ? nil : content
        syncRevision += 1
        for key in entryOrder { entries[key]?.current = false }
        onState?()
        scheduleIndex()
        if !isMarkdown(path) { scheduleLiveBuild() }
    }

    private func scheduleLiveBuild() {
        guard livePreview, !opening, entry?.project.isMarkdown == false else { return }
        liveTask?.cancel()
        liveTask = Task { [weak self, debounceMs] in
            do { try await Task.sleep(for: .milliseconds(debounceMs)) }
            catch { return }
            guard let self, !Task.isCancelled else { return }
            liveTask = nil
            runBuild(compile: true, automatic: true)
        }
    }

    func save() {
        if let path = activePath, entry?.project.isMarkdown == true || activeFile?.kind == "markdown" {
            runBuild(compile: false, markdown: [path])
        } else {
            build()
        }
    }

    func build() {
        guard entry?.project.isMarkdown == false else { return }
        liveTask?.cancel()
        liveTask = nil
        runBuild(compile: true)
    }

    func cancelBuild() {
        queuedBuild = nil
        liveTask?.cancel()
        liveTask = nil
        buildTask?.cancel()
        aiBuildTask?.cancel()
    }

    func closeProject(afterSaving: (() -> Void)? = nil) -> Bool {
        guard !opening, !building else { return false }
        if !dirty.isEmpty {
            switch confirmLeave() {
            case .cancel: return false
            case .save:
                saveAllAndContinue { [weak self] in
                    self?.returnHome()
                    afterSaving?()
                }
                return false
            case .discard: break
            }
        }
        returnHome()
        return true
    }

    private func returnHome() {
        reset()
        onPreview?(nil)
        onState?()
    }

    var searchScope: SearchScope? {
        guard let project = entry?.project, !opening else { return nil }
        let prefix = project.root.hasSuffix("/") ? project.root : project.root + "/"
        let retainedPaths = loadedFileOrder.filter { $0.hasPrefix(prefix) && files[$0]?.isEditable == true }
        return SearchScope(mainPath: project.mainPath, revision: syncRevision, retainedPaths: retainedPaths)
    }

    func search(_ query: String, in scope: SearchScope) async throws -> [IndexEntry] {
        guard let project = entry?.project, searchScope == scope else { throw CancellationError() }
        var request = BridgeRequest("search", project: project)
        request.query = query
        request.contents = dirty
        request.retainedPaths = scope.retainedPaths
        return try await Bridge.required(request)
    }

    func format(_ text: String) async throws -> String {
        var request = BridgeRequest("format")
        request.text = text
        let result: Formatted = try await Bridge.required(request)
        return result.text
    }

    func forward(_ source: SourcePoint, viewport: Bool, entry requested: String? = nil) async throws -> PDFPoint? {
        guard let key = requested ?? mainPath, let target = entries[key],
              target.current, target.syncAvailable, let pdfPath = target.pdfPath else { return nil }
        var request = BridgeRequest("forward", project: target.project)
        request.settings = settings
        request.pdfPath = pdfPath
        request.source = source
        request.viewport = viewport
        let revision = syncRevision
        let point: PDFPoint? = try await Bridge.optional(request)
        return syncRevision == revision && entries[key]?.pdfGeneration == target.pdfGeneration &&
            (requested != nil || mainPath == key) ? point : nil
    }

    func inverse(_ point: PDFPoint, entry requested: String? = nil) async throws -> SourcePoint? {
        guard let key = requested ?? mainPath, let target = entries[key], target.current,
              target.syncAvailable, let pdfPath = target.pdfPath else { return nil }
        var request = BridgeRequest("inverse", project: target.project)
        request.settings = settings
        request.pdfPath = pdfPath
        request.point = point
        let revision = syncRevision
        let source: SourcePoint? = try await Bridge.optional(request)
        return syncRevision == revision && entries[key]?.pdfPath == pdfPath ? source : nil
    }

    private var documentSaveStatus: String {
        guard entry?.project.isMarkdown == true else { return "已保存" }
        return dirty.isEmpty ? "所有修改已保存" : "保存完成 · 仍有更新的未保存修改"
    }

    private func runBuild(compile: Bool, markdown: Set<String> = [], automatic: Bool = false) {
        guard !opening, let project = entry?.project, !automatic || livePreview else { return }
        if building {
            if compile {
                if queuedBuild != .explicit { queuedBuild = automatic ? .automatic : .explicit }
            } else {
                queuedMarkdownSaves.formUnion(markdown)
            }
            return
        }
        let path = project.mainPath
        let root = project.root.hasSuffix("/") ? project.root : project.root + "/"
        let snapshot = dirty.filter { filePath, _ in
            if compile { return !isMarkdown(filePath) && filePath.hasPrefix(root) }
            return markdown.contains(filePath)
        }
        if !compile, snapshot.isEmpty { updateStatus(documentSaveStatus); return }
        building = true
        if compile {
            syncRevision += 1
            entries[path]?.current = false
        }
        updateStatus(compile ? "正在排版，仍可继续编辑…" : "正在保存…")
        buildTask = Task { [weak self] in
            guard let self else { return }
            defer {
                compilingBuild = false
                buildTask = nil
                finishBuild()
            }
            do {
                let current = try await write(snapshot, project: project)
                guard compile else {
                    if !opening { updateStatus(documentSaveStatus) }
                    return
                }
                guard !opening else { return }
                compilingBuild = true
                let (result, _) = try await compileSavedProject(current)
                if result.success { onPreview?(result.pdfPath) }
                updateStatus(compilationStatus(result, project: current))
            } catch {
                if error is CancellationError || Task.isCancelled {
                    if !opening { updateStatus("编译已取消") }
                } else if opening, !compilingBuild, let onRenameSaveError {
                    updateStatusMessage(error.localizedDescription)
                    await onRenameSaveError(error)
                } else {
                    if !opening { updateStatus(compile ? "编译失败" : "保存失败") }
                    onError?(error)
                }
            }
        }
    }

    private func finishBuild() {
        building = false
        onState?()
        drainBuildRequests()
    }

    private func drainBuildRequests() {
        guard !opening, !building else { return }
        if !queuedMarkdownSaves.isEmpty {
            let paths = queuedMarkdownSaves
            queuedMarkdownSaves.removeAll()
            runBuild(compile: false, markdown: paths)
        }
        if !building, let queuedBuild {
            self.queuedBuild = nil
            runBuild(compile: true, automatic: queuedBuild == .automatic)
        }
    }

    private func compileSavedProject(_ project: Project, aiEntry: String? = nil,
                                     requireCurrent: Bool = false) async throws -> (Compilation, Bool) {
        let revision = syncRevision
        let compiledWith = settings
        var request = BridgeRequest("compile", project: project)
        request.settings = compiledWith
        request.aiCompileEntry = aiEntry
        let result: Compilation = try await Bridge.required(request)
        try Task.checkCancellation()
        loggedEntry = project.mainPath
        entries[project.mainPath]?.compilation = result
        let currentInputs = result.inputsCurrent != false && settings == compiledWith && dirty.keys.allSatisfy(isMarkdown)
        let current = currentInputs && (!requireCurrent || revision == syncRevision)
        if result.success, !requireCurrent || current {
            entries[project.mainPath]?.pdfPath = result.pdfPath
            entries[project.mainPath]?.pdfGeneration += 1
            entries[project.mainPath]?.syncAvailable = result.synctexAvailable
            entries[project.mainPath]?.current = current
        }
        return (result, current)
    }

    private func saveAllAndContinue(_ continuation: @escaping () -> Void) {
        guard let project = entry?.project else { return }
        liveTask?.cancel()
        liveTask = nil
        opening = true
        updateStatus("正在保存修改…")
        let snapshot = dirty
        openingTask = Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await write(snapshot, project: project)
                opening = false
                openingTask = nil
                if dirty.isEmpty {
                    updateStatus("已保存")
                    continuation()
                } else {
                    updateStatus("已保存先前的修改，仍有新编辑")
                }
            } catch {
                opening = false
                openingTask = nil
                updateStatus("保存失败")
                onError?(error)
            }
        }
    }

    private func write(_ snapshot: [String: String], project: Project) async throws -> Project {
        guard !snapshot.isEmpty else { return project }
        var pending: [String: SourceChange] = [:]
        for (filePath, content) in snapshot {
            guard let original = files[filePath]?.content else {
                throw BridgeError(message: "找不到等待保存的文件：\(filePath)")
            }
            pending[filePath] = SourceChange(original: original, content: content)
        }
        var request = BridgeRequest("save", project: project)
        request.changes = pending
        request.retainedPaths = knownFiles(in: project)
        let saved: Project = try await Bridge.required(request)
        let latest = pending.mapValues { $0.original }.merging(dirty) { _, current in current }
        installProject(saved, accepting: Set(pending.keys))
        index = saved.index
        for filePath in pending.keys {
            guard let current = latest[filePath], let saved = files[filePath]?.content else { continue }
            dirty[filePath] = current.utf16.elementsEqual(saved.utf16) ? nil : current
        }
        onState?()
        return saved
    }

    private func scheduleIndex() {
        indexTask?.cancel()
        guard let project = entry?.project else { return }
        indexTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(for: .milliseconds(400))
                var request = BridgeRequest("index", project: project)
                request.contents = dirty
                request.retainedPaths = knownFiles(in: project)
                let updated: ProjectIndex = try await Bridge.required(request)
                guard mainPath == project.mainPath else { return }
                index = updated
                onState?()
            } catch {
                // The project can be temporarily unavailable during external writes.
            }
        }
    }

    private func installProject(_ project: Project, accepting: Set<String> = []) {
        var project = project
        if let previous = projectPath, entries[previous]?.project.isMarkdown == true, !project.isMarkdown {
            projectPath = project.mainPath
        }
        savedProjectName?.apply(to: &project)
        let key = project.mainPath
        if entries[key] == nil { entries[key] = Entry(project: project) }
        else { entries[key]?.project = project }
        for file in project.files {
            let path = cleaned(file.path)
            if dirty[path] == nil || accepting.contains(path) { rememberFile(file) }
        }
    }

    private func rememberFile(_ file: ProjectFile) {
        let path = cleaned(file.path)
        if files.updateValue(file, forKey: path) == nil { loadedFileOrder.append(path) }
    }

    private func reset() {
        syncRevision += 1
        liveTask?.cancel()
        indexTask?.cancel()
        entryRestoreTask?.cancel()
        queuedBuild = nil
        queuedMarkdownSaves.removeAll()
        entries.removeAll()
        savedProjectName = nil
        loggedEntry = nil
        entryOrder.removeAll()
        mainPath = nil
        projectPath = nil
        tabs.removeAll()
        activePath = nil
        dirty.removeAll()
        files.removeAll()
        loadedFileOrder.removeAll()
        index = .empty
        status = "就绪"
    }

    private func knownFiles(in project: Project) -> [String] {
        let root = project.root.hasSuffix("/") ? project.root : project.root + "/"
        return tabs.filter { $0.hasPrefix(root) && (files[$0]?.isEditable ?? false) }
    }

    private func compilationStatus(_ result: Compilation, project: Project) -> String {
        guard result.success else { return "编译未完成 · 已保留上次预览，请查看编译输出" }
        let name = project.files.first { $0.path == project.mainPath }?.relativePath
            ?? URL(fileURLWithPath: project.mainPath).lastPathComponent
        let seconds = String(format: "%.1f", result.durationMilliseconds / 1000)
        let note = result.synctexAvailable ? "" : " · 未生成 SyncTeX 定位信息"
        return "编译成功 · \(name) · \(result.engine) · \(seconds)s" + note
    }

    private func cleaned(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    private func isMarkdown(_ path: String) -> Bool {
        let suffix = URL(fileURLWithPath: path).pathExtension.lowercased()
        return suffix == "md" || suffix == "markdown"
    }

    private enum LeaveDecision { case save, discard, cancel }

    private func confirmLeave() -> LeaveDecision {
        let alert = NSAlert()
        alert.messageText = "保存当前工作区中的修改？"
        alert.informativeText = "有 \(dirty.count) 个文件尚未保存。"
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "放弃更改")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .save
        case .alertThirdButtonReturn: return .discard
        default: return .cancel
        }
    }
}
