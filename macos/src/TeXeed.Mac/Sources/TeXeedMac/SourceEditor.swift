import AppKit
import CoreText

private enum SourceContextCommand {
    case comment, indent, outdent, find, replace, format
}

private enum SourceTypography {
    static let leftInset: CGFloat = 12
    static let topInset: CGFloat = 14
}

@MainActor
final class SourceEditor: NSView, NSTextViewDelegate {
    struct NavigationState: Codable, Equatable {
        let selectionLocation: Int
        let selectionLength: Int
        let horizontalOffset: Double
        let verticalOffset: Double
    }

    var onChange: ((String) -> Void)?
    var onSelectionChange: (() -> Void)?
    var onViewportChange: (() -> Void)?
    var onUserInteraction: ((NSEvent?) -> Void)?
    struct PreviewTarget {
        let source: String
        let entry: String
        let open: Bool
        let enabled: Bool
    }
    var previewTarget: ((String) -> PreviewTarget?)?
    var onShowPreview: ((String) -> Void)?
    var onSync: (() -> Void)?
    var onFormat: (() -> Void)?
    var annotationDestinations: (() -> [AIAnnotationDestination])?
    var markingSource: Bool { activeDocument.textView.isAnnotationMarking }
    var annotationDestinationID: String? { activeDocument.textView.annotationDestinationID }
    var onAnnotateSelection: (([AISourceQuote]) -> Void)?
    var onAnnotationModeChanged: ((Bool) -> Void)?
    var onAnnotationError: ((String) -> Void)?
    var onEditAnnotation: ((String, NSView) -> Void)?
    var onAnnotationViewportChanged: (() -> Void)?
    var onMarkdownLink: ((String, String) -> Void)?
    var onMarkdownError: ((String) -> Void)?
    private(set) var annotationAnchor: NSRect?
    var completionLabels: [String] = []
    var completionCitations: [String] = []

    var wordWrap = true {
        didSet { activeDocument.setWrap(wordWrap) }
    }

    var isEditable = true {
        didSet {
            activeDocument.textView.isEditable = isEditable
            searchPanel?.setReplacementEnabled(isEditable && activePath != nil)
        }
    }

    var darkTheme: Bool? {
        didSet { applyTheme() }
    }

    var text: String {
        get { activeDocument.textView.committedText }
        set {
            clearSearchHighlights()
            activeDocument.load(newValue)
            queueAnnotationLayout()
            queueViewportNotification()
            refreshVisibleSearch()
        }
    }

    var location: (line: Int, column: Int) {
        activeDocument.sourceLocation(at: activeDocument.textView.committedSelection.location)
    }

    var viewportLocation: (line: Int, column: Int) { activeDocument.viewportLocation }
    var isViewportAtStart: Bool { activeDocument.navigationState.verticalOffset <= 0.01 }
    var isPresentingMarkdown: Bool { activeDocument.isPresentingMarkdown }
    var markdownModeActionTitle: String { isPresentingMarkdown ? "切换到 Markdown 源码" : "切换到就地编辑" }
    var canInsertMarkdownTable: Bool {
        hasDocumentKeyboardFocus && !activeDocument.textView.hasAdditionalCarets &&
            activeDocument.markdownPresentation?.canInsertTable == true
    }
    func insertMarkdownTable() {
        if canInsertMarkdownTable { activeDocument.markdownPresentation?.chooseTableSize() }
    }
    var isEditingMarkdownCell: Bool { activeDocument.markdownPresentation?.editingCell == true }
    var hasPendingMarkdownCell: Bool { activeDocument.markdownPresentation?.pendingTableEdit == true }

    func flushMarkdownCell() async { await activeDocument.markdownPresentation?.flushTableEdits() }

    private var documents: [String: EditorDocument] = [:]
    private var sourceFontPreferences = SourceFontPreferences.defaults
    private var restoredNavigation: [String: NavigationState] = [:]
    private let emptyDocument = EditorDocument(path: "")
    private var activePath: String?
    var documentPath: String? { activePath }
    var hasDocumentKeyboardFocus: Bool {
        window?.firstResponder === activeDocument.textView && !isHiddenOrHasHiddenAncestor
    }
    private var activeDocument: EditorDocument { activePath.flatMap { documents[$0] } ?? emptyDocument }
    private var viewportNotificationPending = false
    private var reportedViewport: (line: Int, column: Int)?
    private var followingPreview = false
    private var searchPanel: SourceSearchPanel?
    private var searchTask: Task<Void, Never>?
    private var searchKeyMonitor: Any?
    private var searchCache: (context: SearchContext, matches: [SourceSearchMatch])?
    private var searchHighlights: [NSRange] = []
    private var annotationTargets: [SourceAnnotationTarget] = []
    private var annotationOverlay: SourceAnnotationOverlay?
    private var annotationLayoutPending = false
    private var annotationViewport: NSRect?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        showActiveDocument()
    }

    required init?(coder: NSCoder) { nil }

    func openDocument(path: String, text: String, presentMarkdown: Bool = true) {
        if activePath == path {
            let changed = !activeDocument.textView.committedText.utf16.elementsEqual(text.utf16)
            if changed { clearSearchHighlights() }
            activeDocument.load(text)
            if changed { refreshVisibleSearch(); queueAnnotationLayout() }
            queueViewportNotification()
            return
        }
        let shouldFocus = window?.firstResponder === activeDocument.textView || visibleSearchPanel?.focused == true
        searchCache = nil
        searchPanel?.resetReplacementStatus()
        clearSearchHighlights()
        cancelAnnotation()
        dismissSourceAnnotationPopover()
        annotationOverlay?.isHidden = true
        activeDocument.textView.clearAdditionalCarets()
        activeDocument.markdownPresentation?.pendingLink = nil
        activeDocument.scrollView.removeFromSuperview()
        let document = documents[path] ?? EditorDocument(path: path, fontPreferences: sourceFontPreferences,
                                                        presentMarkdown: presentMarkdown)
        documents[path] = document
        activePath = path
        document.load(text)
        showActiveDocument()
        refreshVisibleSearch()
        if shouldFocus { focus() }
    }

    func clearDocument() {
        closeSearch(restoreFocus: false)
        cancelAnnotation()
        dismissSourceAnnotationPopover()
        annotationOverlay?.isHidden = true
        activeDocument.textView.clearAdditionalCarets()
        activeDocument.markdownPresentation?.pendingLink = nil
        activeDocument.scrollView.removeFromSuperview()
        activePath = nil
        emptyDocument.load("")
        showActiveDocument()
    }

    func renameSession(_ previous: String, to next: String) {
        if let document = documents.removeValue(forKey: previous) {
            document.updateLanguage(for: next)
            documents[next] = document
        }
        if let pending = restoredNavigation.removeValue(forKey: previous) { restoredNavigation[next] = pending }
        if activePath == previous {
            dismissSourceAnnotationPopover()
            activePath = next
            queueAnnotationLayout()
        }
    }

    func moveDocument(_ path: String, to editor: SourceEditor) {
        guard self !== editor else { return }
        if let navigation = restoredNavigation.removeValue(forKey: path) {
            editor.restoredNavigation[path] = navigation
        }
        guard let document = documents[path] else { return }
        if activePath == path { clearDocument() }
        documents[path] = nil
        document.setSourceFontPreferences(editor.sourceFontPreferences)
        editor.documents[path] = document
    }

    func applySourceFont(_ preferences: SourceFontPreferences) {
        guard preferences != sourceFontPreferences else { return }
        sourceFontPreferences = preferences
        for document in documents.values { document.setSourceFontPreferences(preferences) }
    }

    func navigationSnapshot() -> [String: NavigationState] {
        documents.mapValues(\.navigationState).merging(restoredNavigation) { _, pending in pending }
    }

    func restoreNavigation(_ saved: [String: NavigationState]) {
        restoredNavigation.merge(saved) { _, current in current }
        restoreActiveNavigation()
    }

    override func layout() {
        super.layout()
        restoreActiveNavigation()
        queueAnnotationLayout()
    }

    func focus() {
        window?.makeFirstResponder(activeDocument.textView)
    }

    /// Move the mounted document without activating its tab or taking the keyboard.
    func followPreview(_ point: SourcePoint, viewport: Bool) -> Bool {
        guard activePath == point.path, !isHiddenOrHasHiddenAncestor,
              bounds.width > 0, bounds.height > 0, !activeDocument.textView.isProvisionalComposition else { return false }
        followingPreview = true
        defer {
            reportedViewport = viewportLocation
            followingPreview = false
        }
        let document = activeDocument
        let source = document.textView.string as NSString
        let start = document.lineStarts[min(max(point.line, 1), document.lineStarts.count) - 1]
        var end = start
        if start < source.length {
            source.getLineStart(nil, end: nil, contentsEnd: &end, for: NSRange(location: start, length: 0))
        }
        var offset = start + min(max(point.column, 1) - 1, end - start)
        if offset < end, (0xDC00...0xDFFF).contains(source.character(at: offset)) { offset -= 1 }
        if !viewport {
            document.textView.clearAdditionalCarets()
            let range = NSRange(location: offset, length: 0)
            document.textView.setSelectedRange(range)
            document.textView.scrollRangeToVisible(range)
        }
        document.positionPreviewViewport(at: viewport ? start : offset)
        return true
    }

    func toggleMarkdownPresentation() {
        activeDocument.toggleMarkdownPresentation()
        focus()
        activeDocument.updateMarkdownCaret()
    }

    func beginAnnotation() {
        guard activePath != nil, onAnnotateSelection != nil else { return }
        handleAnnotation(activeDocument.textView.annotationRanges)
    }

    func cancelAnnotation() {
        guard activeDocument.textView.isAnnotationMarking else { return }
        activeDocument.textView.isAnnotationMarking = false
        onAnnotationModeChanged?(false)
    }

    private func handleAnnotation(_ candidate: [NSRange]) {
        let document = activeDocument
        guard let path = activePath, let onAnnotateSelection, !document.textView.hasMarkedText(),
              !document.textView.isProvisionalComposition else { return }
        let text = document.textView.committedText
        let source = text as NSString
        let ranges = candidate.filter { range in
            range.location != NSNotFound && range.location <= source.length && range.length > 0
                && range.length <= source.length - range.location
        }.sorted { $0.location < $1.location }
        guard !ranges.isEmpty else {
            if !document.textView.isAnnotationMarking {
                document.textView.isAnnotationMarking = true
                document.textView.clearAdditionalCarets()
                focus()
                onAnnotationModeChanged?(true)
            }
            return
        }
        guard ranges.reduce(0, { $0 + $1.length }) <= 40_000 else {
            onAnnotationError?("每次最多批注 4 万个字符。请缩小源码选区。")
            return
        }
        if let window, let first = ranges.first {
            let screen = document.textView.firstRect(forCharacterRange: first, actualRange: nil)
            annotationAnchor = screen.isEmpty ? nil : convert(window.convertFromScreen(screen), from: nil)
            annotationViewport = document.scrollView.contentView.documentVisibleRect
        }
        let revision = sourceAnnotationRevision(text)
        onAnnotateSelection(ranges.map { range in
            AISourceQuote(file: path,
                          startLine: document.sourceLocation(at: range.location).line,
                          endLine: document.sourceLocation(at: NSMaxRange(range) - 1).line,
                          offset: range.location, text: source.substring(with: range), revision: revision)
        })
    }

    func showAnnotationPins(_ targets: [SourceAnnotationTarget]) {
        guard targets != annotationTargets else { return }
        annotationTargets = targets
        if targets.isEmpty {
            annotationOverlay?.removeFromSuperview()
            annotationOverlay = nil
        }
        queueAnnotationLayout()
    }

    private func dismissSourceAnnotationPopover() {
        annotationViewport = nil
        onAnnotationViewportChanged?()
    }

    private func queueAnnotationLayout() {
        guard !annotationLayoutPending, !annotationTargets.isEmpty || annotationViewport != nil else { return }
        annotationLayoutPending = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            annotationLayoutPending = false
            layoutAnnotationPins()
        }
    }

    private func layoutAnnotationPins() {
        guard let path = activePath, !isHiddenOrHasHiddenAncestor else {
            annotationOverlay?.isHidden = true
            return
        }
        let document = activeDocument
        let clip = document.scrollView.contentView
        let visible = clip.documentVisibleRect
        if let annotationViewport, annotationViewport != visible { dismissSourceAnnotationPopover() }
        let targets = annotationTargets.filter { $0.path == path }
        guard !targets.isEmpty, !document.textView.isProvisionalComposition else {
            annotationOverlay?.isHidden = true
            return
        }
        let frame = convert(clip.bounds, from: clip).intersection(bounds)
        guard frame.width > 2, frame.height > 0 else {
            annotationOverlay?.isHidden = true
            return
        }
        let overlay: SourceAnnotationOverlay
        if let existing = annotationOverlay { overlay = existing }
        else {
            overlay = SourceAnnotationOverlay(frame: frame)
            overlay.onEdit = { [weak self] id, pin in
                guard let self else { return }
                annotationViewport = activeDocument.scrollView.contentView.documentVisibleRect
                onEditAnnotation?(id, pin)
            }
            addSubview(overlay, positioned: .above, relativeTo: document.scrollView)
            annotationOverlay = overlay
        }
        if overlay.frame != frame { overlay.frame = frame }
        overlay.isHidden = false
        let rows = document.visibleAnnotationRows(for: targets)
        let width = min(28, max(1, overlay.bounds.width - 2))
        let right = max(0, overlay.bounds.maxX - width - 2)
        var pins: [SourceAnnotationOverlay.Pin] = []
        for (target, row) in rows {
            let y = overlay.convert(NSPoint(x: visible.minX, y: row), from: document.textView).y
            var rect = NSRect(x: right, y: y, width: width, height: 24)
            while pins.contains(where: { $0.frame.intersects(rect) }) {
                if rect.minX >= 30 { rect.origin.x -= 30 }
                else { rect.origin.x = right; rect.origin.y += 26 }
            }
            if rect.intersects(overlay.bounds) { pins.append(.init(target: target, frame: rect)) }
        }
        let isDark = darkTheme ?? (effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        overlay.display(pins, palette: Palette(dark: isDark))
    }

    // Opening a cold file lays out its raw text first. Scroll only after the
    // Markdown line heights have replaced those temporary positions.
    func goToMarkdownAnchor(_ key: String) {
        if let presentation = activeDocument.markdownPresentation, presentation.verifiedLayout == nil {
            presentation.pendingLink = { [weak self, weak presentation] in
                guard let self, let presentation, self.activeDocument.markdownPresentation === presentation,
                      !self.isHiddenOrHasHiddenAncestor else { return }
                self.goToMarkdownAnchor(key)
            }
            return
        }
        if key.isEmpty { go(toLine: 1); return }
        // Reuse the parsed title of the current draft, including inline formatting
        // and Setext syntax. Source mode and formula labels use the shared parser.
        if let layout = activeDocument.markdownPresentation?.verifiedLayout {
            for block in layout.blocks where block.kind == .heading {
                guard let title = block.value else { break }
                if title.range(of: key, options: [.anchored, .caseInsensitive]) != nil ||
                    title.replacingOccurrences(of: " ", with: "-").range(of: key, options: [.anchored, .caseInsensitive]) != nil {
                    let view = activeDocument.textView
                    let start = activeDocument.lineStarts[activeDocument.lineIndex(at: block.start)]
                    let target = NSRange(location: start, length: 0)
                    view.clearAdditionalCarets()
                    view.setSelectedRange(target)
                    view.scrollRangeToVisible(target)
                    return
                }
            }
        }
        if case let .native(parser) = MarkdownCellEditing.shared, let line = parser.anchorTarget(text, key: key) {
            go(toLine: line)
        } else { onMarkdownError?("未找到标题或公式：" + key) }
    }

    func go(toLine line: Int, column: Int = 1, searchResult: Bool = false) {
        let document = activeDocument
        document.textView.clearAdditionalCarets()
        let source = document.textView.string as NSString
        let index = min(max(line, 1), document.lineStarts.count) - 1
        let start = document.lineStarts[index]
        var end = source.length
        if start < source.length {
            source.getLineStart(nil, end: nil, contentsEnd: &end, for: NSRange(location: start, length: 0))
        }
        var offset = start + min(max(column, 1) - 1, end - start)
        if offset < end, (0xDC00...0xDFFF).contains(source.character(at: offset)) { offset -= 1 }
        let target = NSRange(location: offset, length: 0)
        document.textView.setSelectedRange(target)
        focus()
        if searchResult, !document.isPresentingMarkdown { document.positionSearchResult(target) }
        document.textView.scrollRangeToVisible(target)
    }

    // A source preview highlights the requested logical line without editing it.
    func selectPreviewLine(_ line: Int) {
        let document = activeDocument
        let source = document.textView.string as NSString
        let start = document.lineStarts[min(max(line, 1), document.lineStarts.count) - 1]
        var end = start
        if start < source.length {
            source.getLineStart(nil, end: nil, contentsEnd: &end, for: NSRange(location: start, length: 0))
        }
        let selection = NSRange(location: start, length: end - start)
        document.textView.setSelectedRange(selection)
        focus()
        document.textView.scrollRangeToVisible(selection)
    }

    func find(replacing: Bool = false) {
        guard activePath != nil else { return }
        let editor = activeDocument.textView
        editor.clearAdditionalCarets()
        let wasOpen = visibleSearchPanel != nil
        let panel = searchPanel ?? makeSearchPanel()
        if !wasOpen {
            addSubview(panel, positioned: .above, relativeTo: annotationOverlay as NSView? ?? activeDocument.scrollView)
            NSLayoutConstraint.activate([
                panel.topAnchor.constraint(equalTo: topAnchor, constant: SourceTypography.topInset),
                panel.trailingAnchor.constraint(equalTo: trailingAnchor),
                panel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor)
            ])
            monitorSearchKeys()
        }
        let prefill: String?
        let selection = editor.committedSelection
        if (!replacing || !wasOpen), !panel.focused, selection.length > 0,
           NSMaxRange(selection) <= (editor.committedText as NSString).length {
            let selected = (editor.committedText as NSString).substring(with: selection)
            prefill = selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selected.rangeOfCharacter(from: .newlines) != nil
                ? nil : selected
        } else { prefill = nil }
        panel.setReplacementEnabled(isEditable)
        panel.open(replacing: replacing, selectedText: prefill)
        runSearch(.refresh(select: prefill != nil || !wasOpen), debounce: false)
    }

    private var visibleSearchPanel: SourceSearchPanel? { searchPanel?.superview === self ? searchPanel : nil }

    private func makeSearchPanel() -> SourceSearchPanel {
        let panel = SourceSearchPanel(frame: .zero)
        panel.translatesAutoresizingMaskIntoConstraints = false
        let preferredWidth = panel.widthAnchor.constraint(equalToConstant: 256)
        preferredWidth.priority = .defaultHigh
        preferredWidth.isActive = true
        panel.onQueryChange = { [weak self] in self?.runSearch(.refresh(select: true), debounce: true) }
        panel.onStep = { [weak self] in self?.runSearch(.step($0)) }
        panel.onReplace = { [weak self] in self?.runSearch(.replace(all: $0)) }
        panel.onClose = { [weak self] in self?.closeSearch() }
        searchPanel = panel
        applyTheme()
        return panel
    }

    private func closeSearch(restoreFocus: Bool = true) {
        guard let panel = visibleSearchPanel else { return }
        cancelSearchRequest()
        searchCache = nil
        clearSearchHighlights()
        removeSearchKeyMonitor()
        panel.removeFromSuperview()
        if restoreFocus { focus() }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if window !== newWindow {
            cancelSearchRequest()
            removeSearchKeyMonitor()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        monitorSearchKeys()
    }

    override func viewDidHide() {
        super.viewDidHide()
        dismissSourceAnnotationPopover()
        annotationOverlay?.isHidden = true
        cancelSearchRequest()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        queueAnnotationLayout()
        monitorSearchKeys()
        refreshVisibleSearch()
    }

    private func monitorSearchKeys() {
        guard window != nil, visibleSearchPanel != nil, searchKeyMonitor == nil else { return }
        searchKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window, event.window === window, let panel = visibleSearchPanel,
                  !panel.isHiddenOrHasHiddenAncestor, panel.focused || window.firstResponder === activeDocument.textView,
                  (window.firstResponder as? NSTextView)?.hasMarkedText() != true else { return event }
            if panel.handleReturn(event) || handleSearchKey(event) { return nil }
            return event
        }
    }

    private func removeSearchKeyMonitor() {
        if let searchKeyMonitor { NSEvent.removeMonitor(searchKeyMonitor) }
        searchKeyMonitor = nil
    }

    private func handleSearchKey(_ event: NSEvent) -> Bool {
        guard visibleSearchPanel != nil else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.keyCode == 53, modifiers.isEmpty {
            closeSearch()
            return true
        }
        let commandFindNext = event.charactersIgnoringModifiers?.lowercased() == "g" && (modifiers == .command || modifiers == [.command, .shift])
        let functionFindNext = event.keyCode == 99 && (modifiers.isEmpty || modifiers == .shift)
        guard commandFindNext || functionFindNext else { return false }
        runSearch(.step(modifiers.contains(.shift) ? -1 : 1))
        return true
    }

    private struct SearchContext: Equatable {
        let document: ObjectIdentifier
        let text: String
        let query: String
        let options: SourceSearchOptions

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.document == rhs.document && lhs.options == rhs.options
                && lhs.query.utf16.elementsEqual(rhs.query.utf16) && lhs.text.utf16.elementsEqual(rhs.text.utf16)
        }
    }

    private enum SearchAction {
        case refresh(select: Bool)
        case step(Int)
        case replace(all: Bool)

        var replaces: Bool {
            if case .replace = self { return true }
            return false
        }
    }

    private func searchContext() -> SearchContext? {
        guard let panel = visibleSearchPanel, !panel.isHiddenOrHasHiddenAncestor, window != nil,
              activePath != nil, !activeDocument.textView.isProvisionalComposition else { return nil }
        return SearchContext(document: ObjectIdentifier(activeDocument), text: activeDocument.textView.committedText,
                             query: panel.pattern, options: panel.options)
    }

    private func refreshVisibleSearch() {
        guard visibleSearchPanel != nil else { return }
        runSearch(.refresh(select: false), debounce: true)
    }

    private func cancelSearchRequest() {
        searchTask?.cancel()
        searchTask = nil
    }

    private func runSearch(_ action: SearchAction, debounce: Bool = false) {
        cancelSearchRequest()
        guard let panel = visibleSearchPanel, let context = searchContext() else { return }
        guard !context.query.isEmpty else {
            searchCache = nil
            clearSearchHighlights()
            panel.setQueryStatus("")
            if action.replaces { panel.setReplacementStatus("请输入查找内容。"); panel.focusReplacement() }
            return
        }
        if action.replaces && !isEditable {
            panel.setReplacementStatus("当前文件为只读，无法替换。")
            panel.focusReplacement()
            return
        }
        if !action.replaces, let cached = searchCache, cached.context == context {
            useSearchMatches(cached.matches, action: action, panel: panel)
            return
        }
        if searchCache?.context != context {
            searchCache = nil
            clearSearchHighlights()
            panel.setQueryStatus("")
        }
        var request = BridgeRequest("sourceMatches")
        request.text = context.text
        request.query = context.query
        request.sourceSearchOptions = context.options
        if action.replaces { request.sourceSearchReplacement = panel.replacementText }
        let requestedReplacement = request.sourceSearchReplacement
        let requestedSelection = activeDocument.textView.committedSelection
        searchTask = Task { [weak self, weak panel] in
            do {
                if debounce { try await Task.sleep(for: .milliseconds(125)) }
                let result: SourceSearchResult = try await Bridge.required(request)
                try Task.checkCancellation()
                guard let self, let panel, searchContext() == context,
                      requestedReplacement.map({ $0.utf16.elementsEqual(panel.replacementText.utf16) }) ?? true else { return }
                searchTask = nil
                if case .replace(all: false) = action, activeDocument.textView.committedSelection != requestedSelection {
                    panel.setReplacementStatus("选区已移动，请重新替换。")
                    return
                }
                if let error = result.error {
                    if action.replaces { panel.setReplacementStatus(error); panel.focusReplacement() }
                    else { panel.setQueryStatus(error) }
                    return
                }
                if !action.replaces {
                    searchCache = (context, result.matches)
                    installSearchHighlights(result.matches)
                }
                useSearchMatches(result.matches, action: action, panel: panel)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, let self, let panel, searchContext() == context,
                      requestedReplacement.map({ $0.utf16.elementsEqual(panel.replacementText.utf16) }) ?? true else { return }
                searchTask = nil
                if case .replace(all: false) = action, activeDocument.textView.committedSelection != requestedSelection {
                    panel.setReplacementStatus("选区已移动，请重新替换。")
                    return
                }
                if action.replaces { panel.setReplacementStatus(error.localizedDescription); panel.focusReplacement() }
                else { panel.setQueryStatus(error.localizedDescription) }
            }
        }
    }

    private func useSearchMatches(_ matches: [SourceSearchMatch], action: SearchAction, panel: SourceSearchPanel) {
        guard !matches.isEmpty else {
            panel.setQueryStatus("未找到匹配项。")
            if action.replaces { panel.setReplacementStatus("未找到匹配项。"); panel.focusReplacement() }
            return
        }
        panel.setQueryStatus("")
        let selection = activeDocument.textView.committedSelection
        switch action {
        case .refresh(let select):
            if select { selectSearchMatch((matches.first { $0.offset >= selection.location } ?? matches[0]).range) }
        case .step(let direction):
            let match: SourceSearchMatch
            if direction > 0 {
                match = matches.first { $0.offset >= NSMaxRange(selection) && $0.range != selection } ?? matches[0]
            } else {
                match = matches.last { $0.offset < selection.location } ?? matches[matches.count - 1]
            }
            selectSearchMatch(match.range)
        case .replace(let all):
            replaceSearchMatches(matches, all: all, selection: selection, panel: panel)
        }
    }

    private func replaceSearchMatches(_ matches: [SourceSearchMatch], all: Bool, selection: NSRange, panel: SourceSearchPanel) {
        guard isEditable, !activeDocument.textView.isProvisionalComposition else { return }
        let index = all ? nil : matches.firstIndex { $0.range == selection }
        guard all || index != nil else {
            selectSearchMatch((matches.first { $0.offset >= NSMaxRange(selection) } ?? matches[0]).range)
            panel.setReplacementStatus("已选中下一处匹配，点击“替换当前”进行替换。")
            panel.focusReplacement()
            return
        }
        let selected = index.map { [matches[$0]] } ?? matches
        let edits = selected.compactMap { match in
            match.replacement.map { SourceEdit(offset: match.offset, removed: match.length, inserted: $0) }
        }
        guard edits.count == selected.count, let edit = edits.first else { return }
        guard let patch = searchPatch(for: edits) else {
            panel.setReplacementStatus("替换结果包含无法保留的 Unicode 字符。")
            panel.focusReplacement()
            return
        }
        let nextSelection: NSRange
        if all, let selectedIndex = matches.firstIndex(where: { $0.range == selection }) {
            let selectedEdit = edits[selectedIndex]
            let adjustment = edits.prefix(selectedIndex).reduce(0) { offset, edit in
                offset + edit.inserted.utf16.count - edit.removed
            }
            nextSelection = NSRange(location: selectedEdit.offset + adjustment, length: selectedEdit.inserted.utf16.count)
        } else if let index {
            if matches.count > 1 {
                let next = matches[(index + 1) % matches.count]
                let lengthChange = edit.inserted.utf16.count - edit.removed
                let offset = next.offset + (next.offset >= edit.offset + edit.removed ? lengthChange : 0)
                nextSelection = NSRange(location: offset, length: next.length)
            } else {
                nextSelection = NSRange(location: edit.offset + edit.inserted.utf16.count, length: 0)
            }
        } else {
            nextSelection = selectionAfterSourceEdits(selection, edits: edits)
        }
        guard activeDocument.textView.replaceSourceRange(patch.range, with: patch.text, selection: nextSelection) else {
            panel.setReplacementStatus("匹配内容包含只读区域，无法替换。")
            panel.focusReplacement()
            return
        }
        panel.setReplacementStatus("已替换 \(edits.count) 处。")
        focus()
    }

    private func searchPatch(for edits: [SourceEdit]) -> SourcePatch? {
        guard let first = edits.first, let last = edits.last else { return nil }
        let source = Array(activeDocument.textView.committedText.utf16)
        let firstOffset = first.offset
        let lastOffset = last.offset + last.removed
        guard firstOffset >= 0, firstOffset <= lastOffset, lastOffset <= source.count else { return nil }

        // Match offsets are UTF-16. Validate the complete edit before TextKit can
        // replace an isolated surrogate with a replacement character.
        func splitsScalar(_ offset: Int) -> Bool {
            offset > 0 && offset < source.count && (0xDC00...0xDFFF).contains(source[offset])
        }
        let start = firstOffset - (splitsScalar(firstOffset) ? 1 : 0)
        let end = lastOffset + (splitsScalar(lastOffset) ? 1 : 0)
        var result = [UInt16]()
        var cursor = start
        for edit in edits {
            guard edit.offset >= cursor, edit.removed >= 0, edit.offset + edit.removed <= end else { return nil }
            result.append(contentsOf: source[cursor..<edit.offset])
            result.append(contentsOf: edit.inserted.utf16)
            cursor = edit.offset + edit.removed
        }
        result.append(contentsOf: source[cursor..<end])
        let replacement = String(decoding: result, as: UTF16.self)
        guard replacement.utf16.elementsEqual(result) else { return nil }
        return SourcePatch(range: NSRange(location: start, length: end - start), text: replacement)
    }

    private func selectSearchMatch(_ target: NSRange) {
        let editor = activeDocument.textView
        guard target.location >= 0, target.length >= 0,
              target.location <= editor.committedText.utf16.count - target.length else { return }
        editor.setSelectedRange(target)
        editor.scrollRangeToVisible(target)
    }

    private func clearSearchHighlights() {
        guard let layout = activeDocument.textView.layoutManager else { return }
        let length = activeDocument.textView.textStorage?.length ?? 0
        for range in searchHighlights where range.location < length {
            layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSIntersectionRange(range, NSRange(location: 0, length: length)))
        }
        searchHighlights.removeAll(keepingCapacity: true)
    }

    private func installSearchHighlights(_ matches: [SourceSearchMatch]) {
        clearSearchHighlights()
        guard let layout = activeDocument.textView.layoutManager else { return }
        let dark = darkTheme ?? (effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        let color = Palette(dark: dark).accent.withAlphaComponent(dark ? 0.24 : 0.15)
        let length = activeDocument.textView.textStorage?.length ?? 0
        for match in matches where match.offset >= 0 && match.length > 0 && match.offset <= length - match.length {
            layout.addTemporaryAttribute(.backgroundColor, value: color, forCharacterRange: match.range)
            searchHighlights.append(match.range)
        }
    }

    func complete() {
        guard isEditable, activeDocument.usesTeXCommands, !activeDocument.textView.hasAdditionalCarets else { return }
        focus()
        activeDocument.textView.complete(nil)
    }

    func replaceText(_ source: String) {
        let editor = activeDocument.textView
        guard source != editor.string, isEditable else { return }
        let savedLocation = location
        let range = NSRange(location: 0, length: (editor.string as NSString).length)
        guard editor.shouldChangeText(in: range, replacementString: source) else { return }
        editor.textStorage?.replaceCharacters(in: range, with: source)
        editor.didChangeText()
        go(toLine: savedLocation.line, column: savedLocation.column)
    }

    func applyAIReplacement(path: String, expected: String, range: NSRange, replacement: String) -> String? {
        let existing = documents[path]
        let document = existing ?? EditorDocument(path: path)
        if existing == nil {
            document.load(expected)
            documents[path] = document
        }
        let editor = document.textView
        let current = editor.committedText
        guard !editor.isProvisionalComposition, current.utf16.elementsEqual(expected.utf16),
              range.location >= 0, range.length >= 0,
              range.location <= (current as NSString).length - range.length,
              editor.shouldChangeText(in: range, replacementString: replacement) else { return nil }
        editor.breakUndoCoalescing()
        editor.textStorage?.replaceCharacters(in: range, with: replacement)
        editor.didChangeText()
        editor.breakUndoCoalescing()
        if activePath != path { document.recolorEditedText() }
        return editor.committedText
    }

    func replaceMarkdownRange(tableRange: NSRange, expectedTable: String, range: NSRange, replacement: String) -> Bool {
        activeDocument.replaceMarkdownRange(tableRange: tableRange, expectedTable: expectedTable, range: range, replacement: replacement)
    }

    func returnFromMarkdownTable(after offset: Int) {
        activeDocument.returnFromMarkdownTable(after: offset)
    }

    func undoMarkdownTableEdit(redo: Bool) {
        let undo = activeDocument.textView.undoManager
        if redo { undo?.redo() } else { undo?.undo() }
    }

    func toggleComments() {
        guard isEditable, activeDocument.usesTeXCommands else { return }
        let lines = selectedLines()
        let nonempty = lines.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        let uncomment = !nonempty.isEmpty && nonempty.allSatisfy { $0.text.dropFirst($0.indent).hasPrefix("%") }
        let edits = lines.compactMap { line -> SourceEdit? in
            let offset = line.start + line.indent
            if uncomment {
                let tail = line.text.dropFirst(line.indent)
                guard tail.hasPrefix("%") else { return nil }
                return SourceEdit(offset: offset, removed: tail.hasPrefix("% ") ? 2 : 1, inserted: "")
            }
            return SourceEdit(offset: offset, removed: 0, inserted: "% ")
        }
        _ = applySourceEdits(edits)
    }

    func indent(outdent: Bool = false) {
        guard isEditable else { return }
        let edits = selectedLines().compactMap { line -> SourceEdit? in
            if outdent {
                let leading = line.text.prefix(2)
                let length = leading.hasPrefix("\t") ? 1 : leading.prefix(while: { $0 == " " }).count
                guard length > 0 else { return nil }
                return SourceEdit(offset: line.start, removed: length, inserted: "")
            }
            return SourceEdit(offset: line.start, removed: 0, inserted: "  ")
        }
        _ = applySourceEdits(edits)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTheme()
    }

    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
        if replacementString != nil, textView === activeDocument.textView, !searchHighlights.isEmpty {
            clearSearchHighlights()
        }
        return true
    }

    func textDidChange(_ notification: Notification) {
        guard !activeDocument.isLoading, notification.object as? NSTextView === activeDocument.textView else { return }
        activeDocument.recolorEditedText()
        guard !activeDocument.textView.isProvisionalComposition else { return }
        queueAnnotationLayout()
        queueViewportNotification()
        onChange?(text)
        refreshVisibleSearch()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard !activeDocument.isLoading, notification.object as? NSTextView === activeDocument.textView else { return }
        guard !activeDocument.textView.isProvisionalComposition else { return }
        activeDocument.updateCurrentSourceLine()
        activeDocument.updateMarkdownCaret()
        if !followingPreview { onSelectionChange?() }
    }

    func textView(_ textView: NSTextView, completions words: [String], forPartialWordRange charRange: NSRange,
                  indexOfSelectedItem index: UnsafeMutablePointer<Int>?) -> [String] {
        guard activeDocument.usesTeXCommands,
              let query = (textView as? EditorTextView)?.completionQuery, query.range == charRange else { return words }
        let available: [String]
        switch query.kind {
        case .command: available = TeXCompletion.commands
        case .label: available = completionLabels
        case .citation: available = completionCitations
        }
        var seen = query.existingKeys
        return available.compactMap { candidate in
            guard candidate.range(of: query.prefix, options: [.anchored, .caseInsensitive]) != nil || query.prefix.isEmpty,
                  seen.insert(candidate).inserted else { return nil }
            return query.seed + candidate
        }
    }

    private func showActiveDocument() {
        let document = activeDocument
        document.textView.delegate = self
        document.textView.sync = { [weak self] in self?.onSync?() }
        document.textView.tab = { [weak self] outdent in self?.handleTab(outdent: outdent) ?? false }
        document.textView.usesTeXCompletion = document.usesTeXCommands
        document.textView.userInteraction = { [weak self, weak document] event in
            guard let self, document === activeDocument else { return }
            activeDocument.markdownPresentation?.pendingLink = nil
            onUserInteraction?(event)
        }
        document.textView.annotationDestinations = { [weak self] in self?.annotationDestinations?() ?? [] }
        document.textView.annotationAvailable = { [weak self, weak document] in
            guard let self, document === activeDocument else { return false }
            return activePath != nil && onAnnotateSelection != nil
        }
        document.textView.previewTarget = { [weak self, weak document] in
            guard let self, document === activeDocument, let path = activePath,
                  URL(fileURLWithPath: path).pathExtension.lowercased() == "tex" else { return nil }
            return previewTarget?(path)
        }
        document.textView.showPreview = { [weak self] path in self?.onShowPreview?(path) }
        document.textView.contextCommand = { [weak self, weak document] command in
            guard let self, document === activeDocument else { return }
            switch command {
            case .comment:
                if activePath != nil { toggleComments() }
            case .indent:
                if activePath != nil { indent() }
            case .outdent:
                if activePath != nil { indent(outdent: true) }
            case .find:
                find()
            case .replace:
                find(replacing: true)
            case .format:
                if activePath != nil, isEditable, document?.usesTeXCommands == true { onFormat?() }
            }
        }
        document.textView.annotate = { [weak self, weak document] ranges in
            guard let self, document === activeDocument else { return }
            handleAnnotation(ranges)
        }
        document.textView.cancelAnnotation = { [weak self] in self?.cancelAnnotation() }
        document.markdownLink = { [weak self, weak document] source, href in
            guard let self, document === activeDocument else { return }
            if href.hasPrefix("#"), let anchor = href.dropFirst().removingPercentEncoding {
                goToMarkdownAnchor(anchor)
            } else { onMarkdownLink?(source, href) }
        }
        document.markdownError = { [weak self] in self?.onMarkdownError?($0) }
        document.viewportChanged = { [weak self, weak document] in
            guard let self, document === activeDocument else { return }
            queueAnnotationLayout()
            queueViewportNotification()
        }
        document.textView.isEditable = isEditable
        document.scrollView.frame = bounds
        document.scrollView.autoresizingMask = [.width, .height]
        addSubview(document.scrollView, positioned: .below, relativeTo: annotationOverlay as NSView? ?? visibleSearchPanel)
        document.setWrap(wordWrap)
        applyTheme()
        restoreActiveNavigation()
        reportedViewport = nil
        queueAnnotationLayout()
        queueViewportNotification()
    }

    private func applyTheme() {
        let isDark = darkTheme ?? (effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        activeDocument.setPalette(EditorPalette(dark: isDark))
        searchPanel?.applyTheme(Palette(dark: isDark))
        queueAnnotationLayout()
        if let (_, matches) = searchCache, visibleSearchPanel != nil { installSearchHighlights(matches) }
    }

    private func queueViewportNotification() {
        guard !viewportNotificationPending else { return }
        viewportNotificationPending = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            viewportNotificationPending = false
            guard activePath != nil, !activeDocument.textView.isProvisionalComposition else { return }
            let point = viewportLocation
            if let old = reportedViewport, point == old { return }
            reportedViewport = point
            onViewportChange?()
        }
    }

    private func restoreActiveNavigation() {
        guard bounds.width > 0, bounds.height > 0, let activePath,
              let pending = restoredNavigation.removeValue(forKey: activePath) else { return }
        activeDocument.restoreNavigation(pending)
        queueViewportNotification()
    }

    private func handleTab(outdent: Bool) -> Bool {
        guard isEditable, activeDocument.usesTeXCommands else { return false }
        let editor = activeDocument.textView
        let selection = editor.selectedRange()
        if !outdent, selection.length == 0 {
            let count = SourceGridUnicode.tabWidth(after: editor.gridColumn(at: selection.location))
            editor.insertText(String(repeating: " ", count: count), replacementRange: selection)
        } else {
            indent(outdent: outdent)
        }
        return true
    }

    private struct SelectedLine {
        let start: Int
        let text: String
        var indent: Int { text.prefix(while: { $0 == " " || $0 == "\t" }).count }
    }

    private struct SourceEdit {
        let offset: Int
        let removed: Int
        let inserted: String
    }

    private func selectedLines() -> [SelectedLine] {
        let document = activeDocument
        let source = text as NSString
        let selection = document.textView.selectedRange()
        let first = document.lineIndex(at: selection.location)
        let last = document.lineIndex(at: selection.length > 0 ? NSMaxRange(selection) - 1 : selection.location)
        return document.lineStarts[first...last].map { start in
            var end = source.length
            if start < source.length {
                source.getLineStart(nil, end: nil, contentsEnd: &end, for: NSRange(location: start, length: 0))
            }
            return SelectedLine(start: start, text: source.substring(with: NSRange(location: start, length: end - start)))
        }
    }

    private struct SourcePatch {
        let range: NSRange
        let text: String
    }

    private func applySourceEdits(_ edits: [SourceEdit]) -> Bool {
        guard let first = edits.first, let last = edits.last else { return false }
        let editor = activeDocument.textView
        let selection = editor.selectedRange()
        let range = NSRange(location: first.offset, length: last.offset + last.removed - first.offset)
        guard range.location >= 0, range.length >= 0, NSMaxRange(range) <= editor.string.utf16.count else { return false }
        let updated = NSMutableString(string: (editor.string as NSString).substring(with: range))
        for edit in edits.reversed() {
            updated.replaceCharacters(in: NSRange(location: edit.offset - first.offset, length: edit.removed), with: edit.inserted)
        }
        let replacement = updated as String
        editor.breakUndoCoalescing()
        guard editor.shouldChangeText(in: range, replacementString: replacement) else { return false }
        editor.textStorage?.replaceCharacters(in: range, with: replacement)
        editor.didChangeText()
        editor.breakUndoCoalescing()
        editor.setSelectedRange(selectionAfterSourceEdits(selection, edits: edits))
        return true
    }

    private func selectionAfterSourceEdits(_ selection: NSRange, edits: [SourceEdit]) -> NSRange {
        func adjustedOffset(_ offset: Int, afterInsertion: Bool) -> Int {
            var adjustment = 0
            for edit in edits {
                if offset < edit.offset || (offset == edit.offset && !afterInsertion) { break }
                let inserted = edit.inserted.utf16.count
                if offset < edit.offset + edit.removed { return edit.offset + adjustment + inserted }
                adjustment += inserted - edit.removed
            }
            return offset + adjustment
        }

        let start = adjustedOffset(selection.location, afterInsertion: true)
        let end = adjustedOffset(NSMaxRange(selection), afterInsertion: selection.length == 0)
        return NSRange(location: start, length: max(0, end - start))
    }
}

@MainActor
final class MarkdownTableSelection: NSObject {
    fileprivate var range: NSRange?

    fileprivate init(_ range: NSRange) {
        self.range = range
    }
}

@MainActor
private final class EditorDocument: NSObject, @preconcurrency NSTextStorageDelegate {
    let textView: EditorTextView
    let scrollView: EditorScrollView
    let ruler: SourceLineRuler
    private lazy var sourceCanvas = SourceScrollCanvas(frame: textView.frame)
    var viewportChanged: (() -> Void)?
    private(set) var lineStarts = [0]
    private(set) var isLoading = false
    private var language: SourceLanguage
    private var path: String
    var usesTeXCommands: Bool { language != .markdown }
    var isPresentingMarkdown: Bool { markdownPresentation != nil }
    private(set) var markdownPresentation: MarkdownTextPresentation?
    private var previouslyPresentedMarkdown: MarkdownTextPresentation.Snapshot?
    private lazy var markdownMath = AIReadingMath()
    var markdownLink: ((String, String) -> Void)?
    var markdownError: ((String) -> Void)?
    private var preferredWrap = true
    private let storage = NSTextStorage()
    private let layoutManager = SourceFixedGridLayout()
    private let container = MarkdownTextContainer()
    private var palette = EditorPalette(dark: false)
    private var fontPreferences: SourceFontPreferences
    private var didApplyPalette = false
    private var uncoloredRange: NSRange?
    private var ungriddedRange: NSRange?
    private var undoGridRange: NSRange?
    private var wrapsLines: Bool?
    private var annotationAnchors: SourceAnnotationAnchors?
    private var pendingTableSelections: NSHashTable<MarkdownTableSelection>?

    init(path: String, fontPreferences: SourceFontPreferences = .defaults, presentMarkdown: Bool = true) {
        self.path = path
        self.fontPreferences = fontPreferences
        language = SourceLanguage(path: path)
        let initialFrame = NSRect(x: 0, y: 0, width: 700, height: 400)
        textView = EditorTextView(frame: initialFrame, textContainer: container)
        scrollView = EditorScrollView(frame: initialFrame)
        ruler = SourceLineRuler(scrollView: scrollView, orientation: .verticalRuler)
        super.init()

        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        storage.delegate = self
        for event in [Notification.Name.NSUndoManagerDidUndoChange, Notification.Name.NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(restoreGridAfterUndo(_:)),
                                                   name: event, object: textView.undoManager)
        }

        textView.acceptsCurrencyInput = CurrencyInput.accepts(path: path)
        textView.hasSourceDocument = !path.isEmpty
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        updateMarkdownInset(live: false)
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isMarkdownDocument = language == .markdown
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.sourceFont = fontPreferences.font(dark: palette.dark)
        textView.font = textView.sourceFont
        textView.setAccessibilityLabel("源码编辑器")

        scrollView.contentView = SourceNavigationClipView(frame: scrollView.contentView.frame)
        showScrollDocument(live: false)
        layoutManager.onSourceLayoutComplete = { [weak scrollView] in
            guard scrollView?.documentView is SourceScrollCanvas else { return }
            scrollView?.needsLayout = true
        }
        scrollView.userInteraction = { [weak textView] in
            textView?.markdownHistory?.cancelPasteReveal()
            textView?.userInteraction?(nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(userDidScroll), name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
        NotificationCenter.default.addObserver(self, selector: #selector(userDidScroll), name: NSScrollView.didLiveScrollNotification, object: scrollView)
        let clip = scrollView.contentView
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(viewportDidChange), name: NSView.boundsDidChangeNotification, object: clip)
        NotificationCenter.default.addObserver(self, selector: #selector(viewportDidChange), name: NSView.frameDidChangeNotification, object: clip)
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.hasVerticalRuler = true
        scrollView.verticalRulerView = ruler
        scrollView.rulersVisible = true
        ruler.clientView = textView
        ruler.clipsToBounds = true
        ruler.document = self
        textView.sourceFontChanged = { [weak ruler] in ruler?.updateWidth() }
        ruler.updateWidth()
        setWrap(true)
        if language == .markdown, presentMarkdown { setMarkdownPresentation(true) }
        textView.markdownFocusChanged = { [weak self] in self?.updateMarkdownCaret() }
        textView.drawMarkdownObjects = { [weak self] rect in self?.markdownPresentation?.draw(in: rect) }
        textView.openMarkdownLink = { [weak self] point in self?.markdownPresentation?.openLink(at: point) == true }
        textView.revealMarkdownObject = { [weak self] point in self?.markdownPresentation?.revealObject(at: point) == true }
        textView.compositionEnded = { [weak self] in
            if let presentation = self?.markdownPresentation { presentation.compositionEnded() }
            else { self?.recolorEditedText() }
        }
    }

    func load(_ source: String) {
        guard textView.committedText != source else { return }
        isLoading = true
        annotationAnchors?.reload()
        for selection in pendingTableSelections?.allObjects ?? [] { selection.range = nil }
        pendingTableSelections = nil
        textView.clearAdditionalCarets()
        let oldOffset = textView.selectedRange().location
        textView.breakUndoCoalescing()
        textView.string = source
        if !isPresentingMarkdown { textView.font = textView.sourceFont }
        updateTypingStyle()
        recolorEditedText()
        textView.undoManager?.removeAllActions()
        textView.setSelectedRange(NSRange(location: min(oldOffset, storage.length), length: 0))
        isLoading = false
        updateCurrentSourceLine()
    }

    func updateLanguage(for path: String) {
        self.path = path
        markdownPresentation?.updatePath(path)
        textView.acceptsCurrencyInput = CurrencyInput.accepts(path: path)
        let next = SourceLanguage(path: path)
        guard language != next else { return }
        language = next
        textView.isMarkdownDocument = next == .markdown
        setMarkdownPresentation(next == .markdown)
        textView.usesTeXCompletion = usesTeXCommands
        recolor(NSRange(location: 0, length: storage.length))
    }

    func toggleMarkdownPresentation() {
        if language == .markdown { setMarkdownPresentation(!isPresentingMarkdown) }
    }

    func updateMarkdownCaret() { markdownPresentation?.updateCaret() }

    private func setMarkdownPresentation(_ enabled: Bool) {
        guard enabled != isPresentingMarkdown else { return }
        ReadingAutoScroll.stop(in: scrollView)
        let anchor = MarkdownSourceViewport.capture(in: textView)
        let previous = previouslyPresentedMarkdown
        previouslyPresentedMarkdown = nil
        scrollView.rulersVisible = !enabled
        showScrollDocument(live: enabled)
        updateMarkdownInset(live: enabled)
        if enabled {
            layoutManager.clear(in: storage)
            let presentation = MarkdownTextPresentation(textView: textView, manager: layoutManager, storage: storage,
                                                        container: container, path: path,
                                                        sourceFont: textView.sourceFont, math: markdownMath)
            markdownPresentation = presentation
            textView.markdownHistory = presentation
            presentation.followLocalLink = { [weak self] href in
                guard let self else { return }
                self.markdownLink?(self.path, href)
            }
            presentation.revealEquationLine = { [weak self] line in
                guard let self, self.lineStarts.indices.contains(line - 1) else { return }
                self.textView.window?.makeFirstResponder(self.textView)
                self.textView.scrollRangeToVisible(NSRange(location: self.lineStarts[line - 1], length: 1))
            }
            presentation.applyBoundaryEdit = { [weak self] range, text, selection in
                guard let self, textView.isEditable else { return false }
                return textView.withSeparateUndoGroup(isolateEvent: true) {
                    self.textView.replaceSourceRange(range, with: text, selection: selection, revealSelection: false)
                }
            }
            presentation.restoreBodySelection = { [weak self] anchor, end in
                self?.textView.restoreMarkdownSelection(anchor: anchor, end: end)
            }
            presentation.captureTableSelection = { [weak self] in self?.captureMarkdownTableSelection() }
            presentation.applyRawTablePatch = { [weak self] start, source, localRange, replacement, selection in
                let tableRange = NSRange(location: start, length: source.utf16.count)
                let range = NSRange(location: start + localRange.location, length: localRange.length)
                return self?.replaceMarkdownRange(tableRange: tableRange, expectedTable: source, range: range,
                                                  replacement: replacement, originalSelection: selection?.range) == true
            }
            presentation.returnToDocument = { [weak self] in self?.returnFromMarkdownTable(after: $0, before: $1) }
            presentation.onTableContextMenu = { [weak self] point in self?.textView.markdownTableContextMenu(at: point) }
            presentation.onError = { [weak self] in self?.markdownError?($0) }
            presentation.start(color: palette.foreground, dark: palette.dark, previous: previous)
            textView.snapMarkdownCaret()
        } else {
            previouslyPresentedMarkdown = language == .markdown ? markdownPresentation?.snapshot : nil
            markdownPresentation?.stop()
            markdownPresentation = nil
            textView.markdownHistory = nil
            textView.font = textView.sourceFont
            recolor(NSRange(location: 0, length: storage.length))
        }
        updateTypingStyle()
        ruler.updateWidth()
        setWrap(preferredWrap)
        if !enabled { scrollView.layoutSubtreeIfNeeded() }
        anchor?.restore(in: textView)
        updateCurrentSourceLine()
    }

    private func captureMarkdownTableSelection() -> MarkdownTableSelection {
        let selection = MarkdownTableSelection(textView.selectedRange())
        if pendingTableSelections == nil { pendingTableSelections = .weakObjects() }
        pendingTableSelections?.add(selection)
        return selection
    }

    func replaceMarkdownRange(tableRange: NSRange, expectedTable: String, range: NSRange, replacement: String,
                              originalSelection: NSRange? = nil) -> Bool {
        let source = storage.string as NSString
        guard textView.isEditable, tableRange.location >= 0, tableRange.length >= 0, NSMaxRange(tableRange) <= source.length,
              range.location >= tableRange.location, range.length >= 0, NSMaxRange(range) <= NSMaxRange(tableRange),
              source.substring(with: tableRange).utf16.elementsEqual(expectedTable.utf16) else { return false }
        let selection = textView.selectedRange()
        let beforeHistory = originalSelection ?? selection
        let length = replacement.utf16.count
        let afterHistory = selectionByApplyingMarkdownPatch(range, length: length, to: beforeHistory)
        let updatedSelection = selection == beforeHistory ? afterHistory
            : selectionByApplyingMarkdownPatch(range, length: length, to: selection)
        return textView.withSeparateUndoGroup(isolateEvent: true) {
            textView.replaceSourceRange(range, with: replacement, selection: updatedSelection,
                                        historySelections: (beforeHistory, afterHistory), revealSelection: false)
        }
    }

    private func selectionByApplyingMarkdownPatch(_ patch: NSRange, length: Int, to selection: NSRange) -> NSRange {
        func adjusted(_ offset: Int, afterInsertion: Bool) -> Int {
            if offset < patch.location || (offset == patch.location && (patch.length > 0 || !afterInsertion)) { return offset }
            if offset >= NSMaxRange(patch) { return offset + length - patch.length }
            return patch.location + (afterInsertion ? length : 0)
        }
        let start = adjusted(selection.location, afterInsertion: true)
        let end = adjusted(NSMaxRange(selection), afterInsertion: selection.length == 0)
        return NSRange(location: start, length: max(0, end - start))
    }

    func returnFromMarkdownTable(after offset: Int, before: Bool = false) {
        let source = storage.string as NSString
        var end = min(max(0, offset), source.length)
        if before {
            while end > 0 && [10, 13].contains(source.character(at: end - 1)) { end -= 1 }
        } else {
            if end < source.length, source.character(at: end) == 13 { end += 1 }
            if end < source.length, source.character(at: end) == 10 { end += 1 }
        }
        let selection = NSRange(location: end, length: 0)
        textView.setSelectedRange(selection)
        textView.scrollRangeToVisible(selection)
        textView.window?.makeFirstResponder(textView)
    }

    private func showScrollDocument(live: Bool) {
        let canvas = !live && !path.isEmpty
        let previous = textView.window
        let focused = previous?.firstResponder === textView
        textView.removeFromSuperview()
        if canvas {
            sourceCanvas.source = textView
            sourceCanvas.addSubview(textView)
            textView.setFrameOrigin(.zero)
        }
        scrollView.documentView = canvas ? sourceCanvas : textView
        if focused { previous?.makeFirstResponder(textView) }
    }

    func setWrap(_ enabled: Bool) {
        preferredWrap = enabled
        let wrapped = enabled || isPresentingMarkdown
        textView.autoresizingMask = wrapped && (isPresentingMarkdown || path.isEmpty) ? [.width] : []
        (scrollView.documentView as? SourceScrollCanvas)?.wraps = wrapped
        guard wrapsLines != wrapped else { return }
        wrapsLines = wrapped
        textView.isHorizontallyResizable = !wrapped
        container.widthTracksTextView = wrapped
        container.containerSize = NSSize(width: wrapped ? max(scrollView.contentSize.width, 1) : CGFloat.greatestFiniteMagnitude,
                                         height: CGFloat.greatestFiniteMagnitude)
        if wrapped { textView.setFrameSize(NSSize(width: scrollView.contentSize.width, height: textView.frame.height)) }
        scrollView.hasHorizontalScroller = !wrapped
        ruler.needsDisplay = true
        viewportChanged?()
    }

    func setPalette(_ colors: EditorPalette) {
        guard !didApplyPalette || palette.dark != colors.dark else { return }
        didApplyPalette = true
        palette = colors
        updateSourceFont()
        textView.backgroundColor = colors.background
        textView.textColor = colors.foreground
        textView.insertionPointColor = Palette(dark: colors.dark).revisionCaret
        textView.selectedTextAttributes = [.backgroundColor: colors.selection, .foregroundColor: colors.selectionInk]
        updateTypingStyle()
        scrollView.backgroundColor = colors.background
        ruler.palette = colors
        ruler.updateWidth()
        if let markdownPresentation { markdownPresentation.updateColor(colors.foreground, dark: colors.dark, sourceFont: textView.sourceFont) }
        else { recolor(NSRange(location: 0, length: storage.length)) }
        ruler.needsDisplay = true
        updateCurrentSourceLine()
    }

    func setSourceFontPreferences(_ preferences: SourceFontPreferences) {
        guard preferences != fontPreferences else { return }
        let anchor = MarkdownSourceViewport.capture(in: textView)
        fontPreferences = preferences
        updateSourceFont()
        markdownPresentation?.updateSourceFont(textView.sourceFont)
        updateTypingStyle()
        if !isPresentingMarkdown { applySourceGrid(in: NSRange(location: 0, length: storage.length)) }
        ruler.updateWidth()
        updateCurrentSourceLine()
        anchor?.restore(in: textView)
    }

    private func updateSourceFont() {
        let font = fontPreferences.font(dark: palette.dark)
        guard textView.sourceFont != font else { return }
        textView.sourceFont = font
        if !isPresentingMarkdown { textView.font = font }
    }

    private func applySourceGrid(in range: NSRange) {
        layoutManager.apply(to: range, in: storage, font: textView.sourceFont)
    }

    private func updateTypingStyle() {
        if let markdownPresentation {
            textView.defaultParagraphStyle = .default
            textView.typingAttributes = [.font: markdownPresentation.readingFont, .foregroundColor: palette.foreground]
            return
        }

        let font = textView.sourceFont
        let style = NSMutableParagraphStyle()
        style.tabStops = []
        style.defaultTabInterval = font.pointSize
        if font.fontName.hasPrefix("Sarasa-Mono-SC-") { style.minimumLineHeight = font.ascender - font.descender }
        textView.defaultParagraphStyle = style
        textView.typingAttributes = [.font: font, .foregroundColor: palette.foreground, .paragraphStyle: style]

        guard storage.length > 0, storage.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle != style else { return }
        storage.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: storage.length))
    }

    func lineIndex(at offset: Int) -> Int {
        EditorLineIndex.line(at: offset, starts: lineStarts)
    }

    func updateCurrentSourceLine() {
        guard !path.isEmpty, !isPresentingMarkdown else {
            textView.highlightSourceLine(nil, color: nil)
            return
        }
        let selection = textView.committedSelection
        let caret = textView.selectionAffinity == .downstream ? NSMaxRange(selection) : selection.location
        let line = lineIndex(at: caret)
        let start = lineStarts[line]
        let end = line + 1 < lineStarts.count ? lineStarts[line + 1] : storage.length
        textView.highlightSourceLine(NSRange(location: start, length: end - start), color: palette.currentLine)
    }

    func sourceLocation(at offset: Int) -> (line: Int, column: Int) {
        let index = lineIndex(at: offset)
        return (index + 1, offset - lineStarts[index] + 1)
    }

    var viewportLocation: (line: Int, column: Int) {
        let visible = scrollView.contentView.documentVisibleRect
        let inset = textView.textContainerOrigin.y
        guard storage.length > 0, visible.minY > inset + 0.01, visible.width > 0, visible.height > 0 else { return (1, 1) }
        let center = NSPoint(x: 0, y: max(0, visible.midY - inset))
        let glyph = layoutManager.glyphIndex(for: center, in: container)
        if layoutManager.extraLineFragmentTextContainer === container,
           let last = lineStarts.last, last == storage.length, center.y >= layoutManager.extraLineFragmentRect.minY {
            return sourceLocation(at: last)
        }
        guard layoutManager.isValidGlyphIndex(glyph) else { return sourceLocation(at: storage.length) }
        var row = NSRange()
        layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &row)
        return sourceLocation(at: layoutManager.characterIndexForGlyph(at: row.location))
    }

    var navigationState: SourceEditor.NavigationState {
        let selection = textView.committedSelection
        let offset = scrollView.contentView.bounds.origin
        return SourceEditor.NavigationState(selectionLocation: selection.location, selectionLength: selection.length,
                                            horizontalOffset: offset.x, verticalOffset: offset.y)
    }

    func visibleAnnotationRows(for targets: [SourceAnnotationTarget]) -> [(SourceAnnotationTarget, CGFloat)] {
        let visible = scrollView.contentView.documentVisibleRect
        let text = storage.string as NSString
        guard text.length > 0, !visible.isEmpty else { return [] }
        let anchors = annotationAnchors ?? SourceAnnotationAnchors()
        annotationAnchors = anchors
        let origin = textView.textContainerOrigin
        let area = visible.offsetBy(dx: -origin.x, dy: -origin.y)
        layoutManager.ensureLayout(forBoundingRect: area, in: container)
        let glyphs = layoutManager.glyphRange(forBoundingRectWithoutAdditionalLayout: area, in: container)
        let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        return targets.compactMap { target in
            guard let offset = anchors.offset(for: target, in: text), offset >= 0 else { return nil }
            if offset == text.length, layoutManager.extraLineFragmentTextContainer === container {
                let extra = layoutManager.extraLineFragmentRect
                guard area.minY <= extra.minY, extra.minY < area.maxY, area.minX <= extra.minX else { return nil }
                return (target, extra.minY + origin.y)
            }
            guard NSLocationInRange(offset, characters) else { return nil }
            let glyph = layoutManager.glyphIndexForCharacter(at: offset)
            let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let x = line.minX + layoutManager.location(forGlyphAt: glyph).x
            guard x >= area.minX, x <= area.maxX, line.minY >= area.minY, line.minY < area.maxY else { return nil }
            return (target, line.minY + origin.y)
        }
    }

    func positionSearchResult(_ target: NSRange) {
        guard target.location < storage.length, let clip = scrollView.contentView as? SourceNavigationClipView else { return }
        layoutManager.ensureLayout(forCharacterRange: NSRange(location: target.location, length: 1))
        let glyph = layoutManager.glyphIndexForCharacter(at: target.location)
        let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let visible = clip.bounds
        guard visible.height > 0 else { return }
        let centered = fragment.midY + textView.textContainerOrigin.y - visible.height / 2
        // Match the original editor's small-scroll threshold and its line-centered jumps.
        let offset = abs(centered - visible.minY) > 0.3 * visible.height ? max(0, centered) : visible.minY
        var proposed = visible
        proposed.origin = NSPoint(x: 0, y: offset)
        clip.includeNavigationViewport(proposed)
        clip.scroll(to: clip.constrainBoundsRect(proposed).origin)
        scrollView.reflectScrolledClipView(clip)
    }

    func positionPreviewViewport(at offset: Int) {
        guard let clip = scrollView.contentView as? SourceNavigationClipView else { return }
        let fragment: NSRect
        if offset < storage.length {
            layoutManager.ensureLayout(forCharacterRange: NSRange(location: offset, length: 1))
            let glyph = layoutManager.glyphIndexForCharacter(at: offset)
            fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        } else {
            if offset > 0 { layoutManager.ensureLayout(forCharacterRange: NSRange(location: offset - 1, length: 1)) }
            fragment = layoutManager.extraLineFragmentRect
        }
        var destination = clip.bounds
        destination.origin.y = max(0, fragment.midY + textView.textContainerOrigin.y - destination.height / 2)
        clip.includeNavigationViewport(destination)
        clip.scroll(to: clip.constrainBoundsRect(destination).origin)
        scrollView.reflectScrolledClipView(clip)
    }

    func restoreNavigation(_ state: SourceEditor.NavigationState) {
        let source = storage.string as NSString
        let start = min(max(state.selectionLocation, 0), source.length)
        let length = min(max(state.selectionLength, 0), source.length - start)
        let selection = source.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: length))
        textView.setSelectedRange(length == 0 ? NSRange(location: selection.location, length: 0) : selection)

        let clip = scrollView.contentView
        let horizontal = state.horizontalOffset.isFinite ? state.horizontalOffset : 0
        let vertical = state.verticalOffset.isFinite ? state.verticalOffset : 0
        let proposed = NSRect(origin: NSPoint(x: horizontal, y: vertical), size: clip.bounds.size)
        let textRect = proposed.offsetBy(dx: -textView.textContainerOrigin.x, dy: -textView.textContainerOrigin.y)
        layoutManager.ensureLayout(forBoundingRect: textRect, in: container)
        scrollView.layoutSubtreeIfNeeded()
        if !isPresentingMarkdown { (clip as? SourceNavigationClipView)?.includeNavigationViewport(proposed) }
        let visible = clip.constrainBoundsRect(NSRect(origin: proposed.origin, size: clip.bounds.size))
        clip.scroll(to: visible.origin)
        scrollView.reflectScrolledClipView(clip)
    }

    @objc private func viewportDidChange(_ notification: Notification) {
        if let canvas = scrollView.documentView as? SourceScrollCanvas, canvas.viewportSize != scrollView.contentView.bounds.size {
            scrollView.needsLayout = true
        }
        if isPresentingMarkdown { updateMarkdownInset(live: true) }
        markdownPresentation?.viewportChanged()
        viewportChanged?()
    }

    private func updateMarkdownInset(live: Bool) {
        let margin = max(20, floor((scrollView.contentSize.width - 880) / 2))
        let inset = live ? NSSize(width: margin, height: 22) : NSSize(width: 0, height: SourceTypography.topInset)
        if textView.textContainerInset != inset { textView.textContainerInset = inset }
        let padding: CGFloat = live ? 5 : 0
        if container.lineFragmentPadding != padding { container.lineFragmentPadding = padding }
    }

    @objc private func userDidScroll(_ notification: Notification) {
        textView.markdownHistory?.cancelPasteReveal()
        textView.userInteraction?(nil)
    }

    // Paragraph attribute fixing can widen a character edit to the whole quote.
    // Keep the original range so rapid follow-up input still sees the surrounding inline spans.
    private var pendingCharacters: (range: NSRange, delta: Int)?

    func textStorage(_ textStorage: NSTextStorage, willProcessEditing editedMask: NSTextStorageEditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        pendingCharacters = isPresentingMarkdown && editedMask.contains(.editedCharacters) ? (editedRange, delta) : nil
    }

    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                     range processedRange: NSRange, changeInLength delta: Int) {
        let pending = pendingCharacters
        pendingCharacters = nil
        guard editedMask.contains(.editedCharacters) else { return }
        let editedRange: NSRange
        if let pending, pending.delta == delta, processedRange.location <= pending.range.location,
           NSMaxRange(pending.range) <= NSMaxRange(processedRange) {
            editedRange = pending.range
        } else { editedRange = processedRange }
        textView.updateInputRegions(storage: textStorage, edited: editedRange, delta: delta)
        if !isLoading {
            annotationAnchors?.edit(range: editedRange, delta: delta)
            if let pendingTableSelections, pendingTableSelections.count > 0 {
                // Queued cell edits keep their input-time selection in the current document coordinates.
                let patch = NSRange(location: editedRange.location, length: max(0, editedRange.length - delta))
                for selection in pendingTableSelections.allObjects {
                    if let range = selection.range {
                        selection.range = selectionByApplyingMarkdownPatch(patch, length: editedRange.length, to: range)
                    }
                }
            }
        }
        previouslyPresentedMarkdown = nil
        let source = storage.string as NSString
        lineStarts = EditorLineIndex.starts(in: source)

        let lower = min(editedRange.location, source.length)
        let upper = min(NSMaxRange(editedRange), source.length)
        // A line break can separate the old opening and closing math delimiters.
        // Reapply both lines, including the suffix after the inserted newline.
        let around = NSRange(location: max(0, lower - 1), length: min(source.length, upper + 1) - max(0, lower - 1))
        uncoloredRange = uncoloredRange == nil ? source.lineRange(for: around) : NSRange(location: 0, length: source.length)
        if !isPresentingMarkdown {
            let first = max(0, lower - 1)
            let end = min(source.length, upper + 1)
            let grid = NSRange(location: first, length: end - first)
            let full = NSRange(location: 0, length: source.length)
            if let undo = textView.undoManager, undo.isUndoing || undo.isRedoing {
                undoGridRange = undoGridRange == nil ? grid : full
            } else {
                ungriddedRange = ungriddedRange == nil ? grid : full
            }
        }
        markdownPresentation?.textChanged(in: editedRange, delta: delta)
    }

    @objc private func restoreGridAfterUndo(_ event: Notification) {
        guard let range = undoGridRange else { return }
        undoGridRange = nil
        guard !isPresentingMarkdown else { return }
        // TextKit restores archived text attributes during Undo. Recalculate grid advances from the restored text.
        applySourceGrid(in: range)
        updateCurrentSourceLine()
    }

    func recolorEditedText() {
        guard let range = uncoloredRange else { return }
        if !isPresentingMarkdown, textView.hasMarkedText() { return }
        uncoloredRange = nil
        let pendingGrid = ungriddedRange
        ungriddedRange = nil
        // Layout-manager glyph ranges are current after NSTextStorage finishes the edit.
        if let markdownPresentation {
            if !textView.hasMarkedText() { markdownPresentation.updateAfterEdit(in: range) }
        } else {
            if let pendingGrid { applySourceGrid(in: pendingGrid) }
            recolor(range, refreshGrid: false)
        }
        ruler.updateWidth()
        ruler.needsDisplay = true
        if !isLoading { updateCurrentSourceLine() }
    }

    private func recolor(_ range: NSRange, refreshGrid: Bool = true) {
        guard range.length > 0, markdownPresentation == nil else { return }
        if refreshGrid { applySourceGrid(in: range) }
        let source = storage.string
        layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
        for rule in language.rules {
            let color = palette.color(for: rule.kind)
            for match in rule.expression.matches(in: source, options: [.withTransparentBounds, .withoutAnchoringBounds], range: range) {
                layoutManager.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: match.range(at: rule.capture))
            }
        }
    }
}

@MainActor
private final class SourceNavigationClipView: NSClipView {
    private var trailingSpace: CGFloat = 0

    override var documentRect: NSRect {
        var rect = super.documentRect
        rect.size.height += trailingSpace
        return rect
    }

    func includeNavigationViewport(_ proposed: NSRect) {
        trailingSpace = min(proposed.height / 2, max(0, proposed.maxY - super.documentRect.maxY))
    }

    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var bounds = super.constrainBoundsRect(proposedBounds)
        if trailingSpace > 0 {
            let limit = max(documentRect.minY, documentRect.maxY - proposedBounds.height)
            bounds.origin.y = min(max(proposedBounds.minY, documentRect.minY), limit)
        }
        return bounds
    }
}

@MainActor
private final class SourceScrollCanvas: NSView, TeXeedWindowContextMenu {
    weak var source: EditorTextView?
    var wraps = true
    private(set) var viewportSize: NSSize = .zero
    override var isFlipped: Bool { true }

    func updateExtent(in scroll: NSScrollView) {
        guard let source, let manager = source.layoutManager, let container = source.textContainer,
              let count = source.textStorage?.length else { return }
        let viewport = scroll.contentView.bounds.size
        viewportSize = viewport
        let gutter = scroll.rulersVisible ? (scroll.verticalRulerView?.ruleThickness ?? 0) : 0
        let width = max(1, viewport.width - gutter)
        if wraps, abs(source.frame.width - width) > 0.5 {
            source.setFrameSize(NSSize(width: width, height: source.frame.height))
        }
        var height = source.frame.height
        // Only use finished TextKit fragments; never force end-to-end layout to compute a scrollbar.
        if count > 0, manager.firstUnlaidCharacterIndex() >= count {
            let last: NSRect
            if manager.extraLineFragmentTextContainer === container, manager.extraLineFragmentRect.height > 0 {
                last = manager.extraLineFragmentRect
            } else if manager.firstUnlaidGlyphIndex() > 0 {
                last = manager.lineFragmentRect(forGlyphAt: manager.firstUnlaidGlyphIndex() - 1,
                                                effectiveRange: nil, withoutAdditionalLayout: true)
            } else {
                last = .zero
            }
            if last.minY > 0 { height = max(height, last.minY + viewport.height) }
        }
        let extent = NSSize(width: wraps ? width : max(width, source.frame.width), height: height)
        if frame.size != extent { setFrameSize(extent) }
    }

    override func mouseDown(with event: NSEvent) { source?.mouseDown(with: event) }
    override func menu(for event: NSEvent) -> NSMenu? { source?.menu(for: event) }
    func prepareWindowContextMenu(for event: NSEvent) { source?.prepareWindowContextMenu(for: event) }
    func windowContextMenu(at point: NSPoint) -> NSMenu? { source?.windowContextMenu(at: point) }
}

@MainActor
private final class EditorScrollView: NSScrollView {
    override func viewWillMove(toWindow next: NSWindow?) {
        if window !== next { ReadingAutoScroll.stop(in: self) }
        super.viewWillMove(toWindow: next)
    }

    override func viewDidHide() {
        ReadingAutoScroll.stop(in: self)
        super.viewDidHide()
    }

    var userInteraction: (() -> Void)?

    override func layout() {
        super.layout()
        (documentView as? SourceScrollCanvas)?.updateExtent(in: self)
    }

    override func scrollWheel(with event: NSEvent) {
        userInteraction?()
        super.scrollWheel(with: event)
    }
}

@MainActor
private final class EditorTextView: CurrencyTextView, MarkdownAnnotationHost, TeXeedWindowContextMenu, ReadingDragSurface {
    private static let sourceLineType = NSPasteboard.PasteboardType("org.texeed.source-line")
    private static let sourceClipboardNewline = "\r\n"
    private static let sourceDelimiterKeys: Set<String> = ["{", "[", "}", "]"]
    var hasSourceDocument = false
    private var sourcePasteboard: NSPasteboard { NSPasteboard.general }
    var sync: (() -> Void)?
    var tab: ((Bool) -> Bool)?
    var userInteraction: ((NSEvent?) -> Void)?
    var annotationDestinationID: String?
    var annotationDestinations: (() -> [AIAnnotationDestination])?
    var annotationAvailable: (() -> Bool)?
    var previewTarget: (() -> SourceEditor.PreviewTarget?)?
    var showPreview: ((String) -> Void)?
    var contextCommand: ((SourceContextCommand) -> Void)?
    var annotate: (([NSRange]) -> Void)?
    var cancelAnnotation: (() -> Void)?
    var markdownFocusChanged: (() -> Void)?
    weak var markdownHistory: MarkdownTextPresentation? {
        didSet {
            if oldValue !== markdownHistory { (window as? TeXeedWindow)?.cancelReadingDrag(for: self) }
            listExit = nil
            dropCaret = nil
        }
    }
    // AppKit normally shifts the entire document to include negative line origins.
    // Horizontal code offsets are local to a fragment, so keep the prose origin fixed.
    override var textContainerOrigin: NSPoint {
        var origin = super.textContainerOrigin
        if markdownHistory != nil { origin.x = textContainerInset.width }
        return origin
    }

    private var listExit: MarkdownEdit.ListExit?
    var drawMarkdownObjects: ((NSRect) -> Void)?
    var openMarkdownLink: ((NSPoint) -> Bool)?
    var revealMarkdownObject: ((NSPoint) -> Bool)?
    var compositionEnded: (() -> Void)?
    var isAnnotationMarking = false {
        didSet {
            if !isAnnotationMarking { annotationDestinationID = nil }
            window?.invalidateCursorRects(for: self)
        }
    }
    var usesTeXCompletion = false
    var isMarkdownDocument = false {
        didSet {
            if isMarkdownDocument {
                let extra = MarkdownPictureTransfer.dragTypes.filter { !registeredDraggedTypes.contains($0) }
                if !extra.isEmpty { registerForDraggedTypes(registeredDraggedTypes + extra) }
            } else { dropCaret = nil }
        }
    }
    var sourceFont = SourceFontPreferences.defaults.font(dark: false) {
        didSet { if sourceFont != oldValue { sourceFontChanged?() } }
    }
    var sourceFontChanged: (() -> Void)?
    private let documentUndo = UndoManager()
    private var resumeTypingGroup = false
    private var carets: [EditorCaret] = []
    private var caretGesture: CaretGesture?
    private var markdownClick: (point: NSPoint, hit: Int, time: TimeInterval)?
    private var pressedMarkdownTask: Int?
    private var markdownEdge: (from: Int, caret: [NSValue])?
    private var markdownWord: (range: NSRange, start: Int)?
    private var sourceSelectionAnchor: (range: NSRange, offset: Int)?
    private var highlightedSourceLine: NSRange?
    private var sourceLineBackground: NSColor?
    private var applyingCaretEdit = false
    private static let markdownDelimiters: Set<String> = ["(", ")", "[", "]", "{", "}", "\"", "'", "\u{60}"]
    override var markdownInput: Bool { isMarkdownDocument && !hasAdditionalCarets }
    override var completesMath: Bool { acceptsCurrencyInput && !hasAdditionalCarets && !isProvisionalComposition }
    override var allowsMathPair: Bool {
        if isMarkdownDocument { return currentCodeFrame == nil }
        let source = string as NSString
        let selection = selectedRange()
        let start = source.lineRange(for: selection).location
        return !TeXCompletion.isComment(source.substring(with: NSRange(location: start, length: selection.location - start)))
    }

    // Each record stores [start, end, bodyStart, bodyEnd] in UTF-16.
    // Reuse cross-line syntax across ordinary insertions during async layout.
    private var inputRegions: [Int]?

    func updateInputRegions(storage: NSTextStorage, edited: NSRange, delta: Int) {
        guard inputRegions != nil else { return }
        guard delta == edited.length, delta > 0, delta <= 64,
              storage.mutableString.rangeOfCharacter(from: Self.structural, options: [], range: edited).location == NSNotFound
        else { inputRegions = nil; return }
        let at = edited.location
        for i in stride(from: 0, to: inputRegions!.count, by: 4) {
            if inputRegions![i+1] < at { continue }
            if at >= inputRegions![i] {
                guard at >= inputRegions![i+2], at <= inputRegions![i+3] else { inputRegions = nil; return }
                inputRegions![i+1] += delta
                inputRegions![i+3] += delta
            } else {
                for j in i..<(i+4) where inputRegions![j] >= 0 { inputRegions![j] += delta }
            }
        }
    }

    private static let structural = CharacterSet(charactersIn: "\r\n$\\~\u{60} \t>")

    override func inMarkdownMath(_ range: NSRange) -> Bool {
        if currentCodeFrame != nil { return false }
        if let layout = markdownHistory?.verifiedLayout {
            for block in layout.blocks where NSLocationInRange(range.location, block.range) || (block.kind == .math && range.location == NSMaxRange(block.range)) {
                if block.kind == .code { return false }
                if block.kind == .math {
                    return range.location >= block.start + 2 && NSMaxRange(range) <= NSMaxRange(block.range) - 2
                }
            }
            for span in layout.inlines where span.kind == .math || span.kind == .code {
                guard range.location > span.revealStart && range.location <= span.revealStart + span.revealLength else { continue }
                guard span.kind == .math, let body = span.body(in: string as NSString) else { return false }
                return range.location >= body.location && NSMaxRange(range) <= NSMaxRange(body)
            }
        } else {
            if inputRegions == nil, case .native(let parser) = MarkdownCellEditing.shared {
                inputRegions = parser.mathInputRegions(string)
            }
            if let regions = inputRegions {
                for i in stride(from: 0, to: regions.count, by: 4) {
                    if regions[i] > range.location { break }
                    if range.location <= regions[i+1] {
                        return regions[i+2] >= 0 && range.location >= regions[i+2] && NSMaxRange(range) <= regions[i+3]
                    }
                }
            }
        }
        return super.inMarkdownMath(range)
    }

    private var typedSourceDelimiter: String?
    private var composition: CaretComposition?
    private var restoringNativeComposition = false
    var hasAdditionalCarets: Bool { !carets.isEmpty }
    var isProvisionalComposition: Bool { composition != nil || restoringNativeComposition }
    var committedSelection: NSRange { composition?.carets.last?.range ?? selectedRange() }
    var annotationRanges: [NSRange] {
        guard !hasMarkedText(), !isProvisionalComposition else { return [] }
        let ranges = hasAdditionalCarets ? carets.map(\.range) : selectedRanges.map(\.rangeValue)
        return ranges.filter { $0.length > 0 }
    }
    var committedText: String {
        let marked = markedRange()
        guard let composition, marked.location != NSNotFound else { return string }
        return (string as NSString).replacingCharacters(in: marked, with: composition.primaryText)
    }
    override var undoManager: UndoManager? { documentUndo }
    var completionQuery: TeXCompletion? {
        guard usesTeXCompletion, !hasAdditionalCarets, selectedRange().length == 0 else { return nil }
        return TeXCompletion(source: string, caret: selectedRange().location)
    }

    override var rangeForUserCompletion: NSRange {
        completionQuery?.range ?? super.rangeForUserCompletion
    }

    override func insertCompletion(_ word: String, forPartialWordRange charRange: NSRange, movement: Int, isFinal flag: Bool) {
        let source = string as NSString
        guard flag, movement != NSTextMovement.cancel.rawValue, charRange.location <= source.length,
              charRange.length <= source.length - charRange.location,
              let template = TeXCompletion.snippets[word],
              NSMaxRange(charRange) == source.length || ![UInt16(0x7B), UInt16(0x5B)].contains(source.character(at: NSMaxRange(charRange))) else {
            super.insertCompletion(word, forPartialWordRange: charRange, movement: movement, isFinal: flag)
            return
        }

        let line = source.lineRange(for: NSRange(location: charRange.location, length: 0))
        let linePrefix = source.substring(with: NSRange(location: line.location, length: charRange.location - line.location))
        let indent = String(linePrefix.prefix(while: { $0 == " " || $0 == "\t" }))
        let newline = source.range(of: "\r\n").location == NSNotFound ? "\n" : "\r\n"
        let rendered = template.replacingOccurrences(of: "\n", with: newline + indent)
        let placeholder = (rendered as NSString).range(of: "¦").location
        let replacement = rendered.replacingOccurrences(of: "¦", with: "")
        super.insertCompletion(replacement, forPartialWordRange: charRange, movement: movement, isFinal: true)
        guard placeholder != NSNotFound else { return }
        let caret = min(charRange.location + placeholder, (string as NSString).length)
        setSelectedRange(NSRange(location: caret, length: 0))
        scrollRangeToVisible(NSRange(location: caret, length: 0))
    }

    private func handleMarkdownEmphasis(_ event: NSEvent) -> Bool {
        guard window?.firstResponder === self, let presentation = markdownHistory,
              !hasMarkedText(), !isProvisionalComposition,
              let operation = MarkdownCellEditor.RangeOperation.emphasis(event) else { return false }
        guard isEditable, !hasAdditionalCarets, let source = textStorage?.mutableString,
              let editor = presentation.codeEditor else { return true }
        let selection = selectedRange()
        let end = NSMaxRange(selection)
        let first = source.lineRange(for: NSRange(location: selection.location, length: 0)).location
        let last = source.lineRange(for: NSRange(location: end, length: 0)).location
        let blocks = presentation.inputBlocks
        var blockIndex = 0, line = first, delta = 0
        var from = selection.location, to = end
        var edits: [(NSRange, String)] = []
        do {
            while line <= last {
                var next = 0, limit = 0
                source.getLineStart(nil, end: &next, contentsEnd: &limit, for: NSRange(location: line, length: 0))
                if line == last { to = end + delta }
                defer { line = max(line + 1, next) }
                if line == limit && first != last { continue }
                while blockIndex < blocks.count && NSMaxRange(blocks[blockIndex].range) <= line { blockIndex += 1 }
                let range = NSRange(location: line, length: limit - line)
                let text = source.substring(with: range)
                if !(selection.length == 0 && selection.location == line + 2 && text == "****") {
                    let protected = blocks[blockIndex...].prefix { $0.start < next }.contains {
                        switch $0.kind {
                        case .table, .math, .image, .code, .thematicBreak: return true
                        default: return false
                        }
                    }
                    if protected { continue }
                }
                guard let change = try editor.formatLine(text, start: max(0, selection.location - line),
                                                         end: min(limit, end) - line, operation: operation, segment: first != last) else { continue }
                if line == first { from = line + change.start }
                if line == last { to = line + delta + change.end }
                delta += change.text.utf16.count - range.length
                // Preserve anchors outside the delimiters and the original line separator.
                let old = text as NSString, new = change.text as NSString
                let common = min(old.length, new.length)
                var left = 0, right = 0
                while left < common && old.character(at: left) == new.character(at: left) { left += 1 }
                while right < common - left && old.character(at: old.length - right - 1) == new.character(at: new.length - right - 1) { right += 1 }
                edits.append((NSRange(location: line + left, length: old.length - left - right),
                              new.substring(with: NSRange(location: left, length: new.length - left - right))))
            }
        } catch {
            presentation.onError?("无法应用 Markdown 格式。")
            return true
        }
        guard !edits.isEmpty, from <= to, to <= source.length + delta else { return true }
        let backward = trackedSourceAnchor(for: selection) == end
        let result = NSRange(location: from, length: to - from)
        withSeparateUndoGroup(isolateEvent: true) {
            for index in edits.indices.reversed() {
                let (range, text) = edits[index]
                let target = index == 0 ? result : NSRange(location: range.location, length: 0)
                guard replaceSourceRange(range, with: text, selection: target, revealSelection: index == 0) else { return }
            }
        }
        rememberSourceAnchor(backward ? to : from, in: result)
        return true
    }

    override func keyDown(with event: NSEvent) {
        if (115...126).contains(event.keyCode) { markdownHistory?.cancelPasteReveal() }
        userInteraction?(event)
        if event.keyCode == 109, !event.isARepeat,
           event.modifierFlags.intersection([.control, .shift, .command, .option]) == .shift,
           openSourceContextMenuFromKeyboard() { return }
        if handleTableInsertion(event) || handleMarkdownEmphasis(event) || handleSourceLineShortcut(event) { return }
        if isAnnotationMarking, event.keyCode == 53 {
            cancelAnnotation?()
            return
        }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if hasAdditionalCarets, modifiers.isDisjoint(with: [.command, .control, .option, .shift]),
           moveAdditionalCarets(for: event.keyCode) { return }
        if hasAdditionalCarets, event.keyCode == 53 {
            clearAdditionalCarets()
            return
        }
        if hasAdditionalCarets, modifiers.contains(.shift), [123, 124, 125, 126].contains(event.keyCode) {
            clearAdditionalCarets()
        }
        if (event.keyCode == 115 && modifiers.isDisjoint(with: [.shift, .control, .option, .command]) ||
            event.keyCode == 123 && modifiers.intersection([.command, .control, .shift, .option]) == .command),
           let home = markdownPosition()?.quoteHome, let manager = layoutManager, home < string.utf16.count {
            let glyph = manager.glyphIndexForCharacter(at: home)
            var line = NSRange()
            _ = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &line)
            let characters = manager.characterRange(forGlyphRange: line, actualGlyphRange: nil)
            if selectedRange().location <= NSMaxRange(characters) {
                restoreMarkdownSelection(anchor: home, end: home)
                return
            }
        }
        if let presentation = markdownHistory, isEditable, event.keyCode == 123 || event.keyCode == 124,
           !hasMarkedText(), !isProvisionalComposition, !hasAdditionalCarets, !modifiers.contains(.command) {
            let selection = selectedRange()
            let back = event.keyCode == 123
            let extend = modifiers.contains(.shift)
            let anchor = trackedSourceAnchor(for: selection) ?? (back ? NSMaxRange(selection) : selection.location)
            let offset = anchor == selection.location ? NSMaxRange(selection) : selection.location
            if (selection.length == 0 || extend),
               let next = presentation.formulaDestination(at: offset, back: back,
                    word: !modifiers.isDisjoint(with: [.control, .option]), extending: extend) {
                restoreMarkdownSelection(anchor: extend ? anchor : next, end: next)
                return
            }
        }
        if let presentation = markdownHistory, !presentation.pictures.isEmpty, isEditable,
           (123...126).contains(event.keyCode) || event.keyCode == 51 || event.keyCode == 117,
           !hasMarkedText(), !isProvisionalComposition, !hasAdditionalCarets, !modifiers.contains(.command),
           let layout = presentation.verifiedLayout, let source = textStorage?.mutableString {
            let selection = selectedRange()
            let reverse = event.keyCode == 123 || event.keyCode == 126
            let anchor = trackedSourceAnchor(for: selection) ?? (reverse ? NSMaxRange(selection) : selection.location)
            let offset = anchor == selection.location ? NSMaxRange(selection) : selection.location
            if let action = presentation.pictures.action(key: event.keyCode, shift: modifiers.contains(.shift),
                    word: !modifiers.isDisjoint(with: [.control, .option]), anchor: anchor, offset: offset,
                    source: source, layout: layout, view: self) {
                switch action {
                case let .select(from, to): restoreMarkdownSelection(anchor: from, end: to)
                case let .remove(range): applyMarkdownEdit(MarkdownEdit(range, ""))
                case .refresh: presentation.refreshPictureEdge()
                }
                return
            }
        }
        if let markdownHistory, (123...126).contains(event.keyCode), isEditable, !hasMarkedText(), !hasAdditionalCarets,
           modifiers.isDisjoint(with: [.command, .option]) {
            let selection = selectedRange()
            let backwards = event.keyCode == 123 || event.keyCode == 126
            let anchor = trackedSourceAnchor(for: selection) ?? (backwards ? NSMaxRange(selection) : selection.location)
            let offset = anchor == selection.location ? NSMaxRange(selection) : selection.location
            if (selection.length == 0 || modifiers.contains(.shift)),
               markdownHistory.enterTable(key: event.keyCode, selecting: modifiers.contains(.shift),
                                          anchor: anchor, offset: offset) { return }
        }
        if usesTeXCompletion, isEditable, modifiers == .control, event.keyCode == 49, !hasMarkedText() {
            if !hasAdditionalCarets { complete(nil) }
            return
        }
        if [36, 76].contains(event.keyCode), modifiers.intersection([.shift, .control, .command, .option]) == .shift,
           performMarkdownEdit({ $0.enter(soft: true, inlines: markdownHistory?.inputInlines ?? []) }) { return }
        let precedingDelimiter = typedSourceDelimiter
        if modifiers.isDisjoint(with: [.control, .command]), let characters = event.characters,
           Self.sourceDelimiterKeys.contains(characters) || (markdownHistory != nil && Self.markdownDelimiters.contains(characters)) {
            typedSourceDelimiter = characters
        } else {
            typedSourceDelimiter = nil
        }
        defer { typedSourceDelimiter = precedingDelimiter }
        guard modifiers.contains(.shift) else {
            super.keyDown(with: event)
            return
        }
        let previous = selectedRange()
        let anchor = trackedSourceAnchor(for: previous)
        super.keyDown(with: event)
        let current = selectedRange()
        guard current != previous else { return }
        let unchangedEdge = current.location == previous.location ? previous.location : NSMaxRange(previous)
        rememberSourceAnchor(anchor ?? unchangedEdge, in: current)
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        if let anchor = sourceSelectionAnchor, ranges.count != 1 || ranges.first?.rangeValue != anchor.range {
            sourceSelectionAnchor = nil
        }
        if let edge = markdownEdge, ranges.count == 1,
           ranges[0].rangeValue == NSRange(location: edge.from, length: 0) {
            super.setSelectedRanges(edge.caret, affinity: affinity, stillSelecting: stillSelecting)
            return
        }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
    }

    override func insertTab(_ sender: Any?) {
        if hasAdditionalCarets { editAdditionalCarets(.tab); return }
        if let layout = markdownHistory?.verifiedLayout,
           performMarkdownEdit({ $0.inlineInput(nil, inlines: layout.inlines) }) { return }
        if performMarkdownEdit({ $0.indent(outdent: false) }) { return }
        if tab?(false) != true { super.insertTab(sender) }
    }

    override func insertBacktab(_ sender: Any?) {
        if hasAdditionalCarets { editAdditionalCarets(.outdent); return }
        if performMarkdownEdit({ $0.indent(outdent: true) }) { return }
        if tab?(true) != true { super.insertBacktab(sender) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if handleTableInsertion(event) || handleMarkdownEmphasis(event) || handleSourceLineShortcut(event) { return true }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "j", let sync {
            userInteraction?(event)
            sync()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    private func handleTableInsertion(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.control, .shift, .command, .option]) == .control,
              event.charactersIgnoringModifiers?.lowercased() == "t", window?.firstResponder === self,
              !hasAdditionalCarets, let markdownHistory, markdownHistory.canInsertTable else { return false }
        if !event.isARepeat { markdownHistory.chooseTableSize() }
        return true
    }

    private func handleSourceLineShortcut(_ event: NSEvent) -> Bool {
        guard hasSourceDocument, !hasMarkedText(),
              [.control, .command].contains(event.modifierFlags.intersection(.deviceIndependentFlagsMask)) else { return false }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "a" where window?.firstResponder === self && currentCodeFrame != nil: selectAll(nil)
        case "c" where canCopySourceLine: copy(nil)
        case "x" where canCutSourceLine: cut(nil)
        case "v": return pasteSourceLineIfPresent()
        default: return false
        }
        return true
    }

    override func selectionRange(forProposedRange proposed: NSRange, granularity: NSSelectionGranularity) -> NSRange {
        // The first click can expose Markdown delimiters under the pointer.
        // Resolve the word against the original glyph until a real drag begins.
        if let word = markdownWord, granularity == .selectByWord, proposed.length <= 1,
           abs(proposed.location - word.start) <= 1 {
            return word.range
        }
        return super.selectionRange(forProposedRange: proposed, granularity: granularity)
    }

    private func markdownWordRange(at hit: Int, in storage: NSTextStorage) -> NSRange {
        var range = storage.doubleClick(at: hit)
        // AppKit includes underscores in identifiers. Clip only markup
        // delimiters, retaining literal underscores in the selected word.
        if let layout = markdownHistory?.verifiedLayout,
           storage.mutableString.range(of: "_", options: .literal, range: range).location != NSNotFound {
            var low = 0, high = layout.inlines.count
            while low < high {
                let mid = low + (high - low) / 2
                if layout.inlines[mid].start < range.location { low = mid + 1 } else { high = mid }
            }
            for item in layout.inlines[low...] {
                if item.start >= NSMaxRange(range) { break }
                guard item.kind == .hidden else { continue }
                let end = NSMaxRange(item.range)
                if end <= hit && end > range.location {
                    range = NSRange(location: end, length: NSMaxRange(range) - end)
                } else if item.start > hit {
                    range.length = item.start - range.location
                }
            }
        }
        return range
    }

    private func trackMarkdownClick(_ event: NSEvent, at point: NSPoint) {
        let first = markdownClick
        markdownClick = nil
        guard markdownHistory != nil, !hasMarkedText(), !hasAdditionalCarets,
              event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]) else { return }
        if event.clickCount == 2, let first, event.timestamp - first.time <= NSEvent.doubleClickInterval,
           hypot(point.x - first.point.x, point.y - first.point.y) <= 4,
           let storage = textStorage, first.hit < storage.length {
            markdownWord = (markdownWordRange(at: first.hit, in: storage), characterIndexForInsertion(at: point))
        } else if event.clickCount == 1, let manager = layoutManager, let container = textContainer {
            let local = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
            let glyph = manager.glyphIndex(for: local, in: container)
            guard manager.isValidGlyphIndex(glyph),
                  manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).contains(local) else { return }
            let hit = manager.characterIndexForGlyph(at: glyph)
            guard let source = textStorage?.mutableString, hit < source.length,
                  let scalar = Unicode.Scalar(source.character(at: hit)), CharacterSet.alphanumerics.contains(scalar) else { return }
            markdownClick = (point, hit, event.timestamp)
        }
    }

    func dragScrollTarget(at point: NSPoint, hit: NSView) -> ReadingDragGesture.Target? {
        guard isMarkdownDocument, let scroll = enclosingScrollView, hit === self,
              !hasMarkedText(), !isProvisionalComposition, !hasAdditionalCarets else { return nil }
        let ranges = selectedRanges, affinity = selectionAffinity, anchor = sourceSelectionAnchor
        let revision = codeRevision, origin = scroll.contentView.bounds.origin
        let responder = window?.firstResponder
        let history = markdownHistory
        let horizontal = history == nil && ReadingDragGesture.Target.overflows(.horizontal, in: scroll) ? scroll : nil
        return .init(surface: self, vertical: scroll, horizontal: horizontal, text: nil,
                     moveFragment: history?.fragmentPan(at: convert(point, from: nil)),
                     restorePress: { [weak self, weak history, weak scroll, weak responder] in
            guard let self, isMarkdownDocument, markdownHistory === history, codeRevision == revision, let scroll else { return }
            if let responder, window?.firstResponder !== responder { window?.makeFirstResponder(responder) }
            if selectedRanges != ranges || selectionAffinity != affinity {
                setSelectedRanges(ranges, affinity: affinity, stillSelecting: false)
            }
            sourceSelectionAnchor = anchor
            if scroll.contentView.bounds.origin != origin {
                scroll.contentView.scroll(to: origin)
                scroll.reflectScrolledClipView(scroll.contentView)
            }
        })
    }

    func readingDragDidStart() { markdownHistory?.cancelPasteReveal() }
    func readingDragDidMove(finished: Bool) {}

    override func mouseDown(with event: NSEvent) {
        pressedMarkdownTask = nil
        markdownHistory?.cancelPasteReveal()
        userInteraction?(event)
        let modifiers = event.modifierFlags
        let point = convert(event.locationInWindow, from: nil)
        if markdownHistory?.beginEquationDrag(at: point) == true || markdownHistory?.code.beginDrag(at: point) == true { return }
        if modifiers.contains(.command), openMarkdownLink?(point) == true { return }
        if modifiers.isDisjoint(with: [.shift, .option, .control, .command]), NSEvent.pressedMouseButtons & 2 == 0,
           let index = markdownHistory?.taskIndex(at: point) {
            pressedMarkdownTask = index
            return
        }
        if modifiers.isDisjoint(with: [.shift, .option, .control, .command]), revealMarkdownObject?(point) == true { return }
        if usesTeXCompletion, modifiers.contains(.option), modifiers.isDisjoint(with: [.shift, .control, .command]) {
            beginCaretGesture(event, additive: true)
        } else {
            let previous = selectedRange()
            let shiftAnchor = modifiers.contains(.shift) ? trackedSourceAnchor(for: previous) ?? previous.location : nil
            clearAdditionalCarets()
            let dragAnchor = markdownHistory != nil && event.clickCount == 1 ? characterIndexForInsertion(at: point) : nil
            trackMarkdownClick(event, at: point)
            if let dragAnchor, modifiers.isDisjoint(with: [.command, .option, .control, .shift]),
               let target = markdownHistory?.inlineClickTarget(dragAnchor) {
                markdownEdge = (dragAnchor, [NSValue(range: NSRange(location: target, length: 0))])
            }
            super.mouseDown(with: event)
            markdownEdge = nil
            markdownWord = nil
            if (window as? TeXeedWindow)?.readingDragOwnsRelease == true { return }
            if let dragAnchor, let up = NSApp.currentEvent, up.type == .leftMouseUp, up.window === window,
               hypot(up.locationInWindow.x - event.locationInWindow.x, up.locationInWindow.y - event.locationInWindow.y) > 3,
               markdownHistory?.dragIntoTable(anchor: dragAnchor, point: convert(up.locationInWindow, from: nil)) == true { return }
            snapMarkdownCaret()
            let current = selectedRange()
            if current.length > 0, current != previous || trackedSourceAnchor(for: current) == nil {
                rememberSourceAnchor(shiftAnchor ?? characterIndexForInsertion(at: point), in: current)
            }
            annotateMarkedSelection()
        }
    }

    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY),
           markdownHistory?.wheelEquation(at: convert(event.locationInWindow, from: nil), delta: event.scrollingDeltaX) == true ||
           markdownHistory?.code.wheel(at: convert(event.locationInWindow, from: nil), delta: event.scrollingDeltaX) == true { return }
        super.scrollWheel(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        if pressedMarkdownTask != nil { return }
        if markdownHistory?.dragEquation(to: convert(event.locationInWindow, from: nil), finished: false) == true { return }
        if markdownHistory?.code.drag(to: convert(event.locationInWindow, from: nil), finished: false) == true { return }
        if caretGesture != nil { moveCaretGesture(event) } else { super.mouseDragged(with: event) }
    }

    override func mouseUp(with event: NSEvent) {
        if let index = pressedMarkdownTask {
            pressedMarkdownTask = nil
            guard NSEvent.pressedMouseButtons & 2 == 0,
                  markdownHistory?.taskIndex(at: convert(event.locationInWindow, from: nil)) == index else { return }
            // A checkbox may be far from the caret. Preserve the current selection and viewport.
            let value = (string as NSString).character(at: index) == 32 ? "x" : " "
            _ = withSeparateUndoGroup(isolateEvent: true) {
                replaceSourceRange(NSRange(location: index, length: 1), with: value,
                                   selection: selectedRange(), revealSelection: false)
            }
            return
        }
        if markdownHistory?.dragEquation(to: convert(event.locationInWindow, from: nil), finished: true) == true { return }
        if markdownHistory?.code.drag(to: convert(event.locationInWindow, from: nil), finished: true) == true { return }
        if caretGesture != nil {
            endCaretGesture(event)
            annotateMarkedSelection()
        } else {
            super.mouseUp(with: event)
        }
    }

    override func otherMouseDown(with event: NSEvent) {
        userInteraction?(event)
        if let markdownHistory, let scroll = enclosingScrollView, markdownHistory.beginAutoScroll(event, in: scroll) { return }
        if usesTeXCompletion, event.buttonNumber == 2 { beginCaretGesture(event, additive: false) }
        else { super.otherMouseDown(with: event) }
    }

    override func scrollToEndOfDocument(_ sender: Any?) {
        guard let scroll = enclosingScrollView, scroll.documentView is SourceScrollCanvas else {
            super.scrollToEndOfDocument(sender)
            return
        }
        let clip = scroll.contentView
        let visible = clip.bounds
        let end = NSRect(origin: NSPoint(x: visible.minX, y: clip.documentRect.maxY), size: visible.size)
        clip.scroll(to: clip.constrainBoundsRect(end).origin)
        scroll.reflectScrolledClipView(clip)
    }

    private enum CodeAction { case body, fence, copyBody, indentSelection, indentAll, undo, redo, cut, copy, paste }
    private struct CodeCommand {
        let action: CodeAction
        let frame: MarkdownCodeLayout.Frame
        let revision: UInt64
        let selection: NSRange
    }

    private var codeRevision: UInt64 = 0

    private var currentCodeFrame: MarkdownCodeLayout.Frame? {
        guard !hasMarkedText(), !hasAdditionalCarets, !isProvisionalComposition else { return nil }
        return markdownHistory?.code.frame(containing: selectedRange())
    }

    override func selectAll(_ sender: Any?) {
        guard let frame = currentCodeFrame, let source = textStorage?.mutableString else { super.selectAll(sender); return }
        let body = frame.content(in: source)
        restoreMarkdownSelection(anchor: body.location, end: NSMaxRange(body))
    }

    @objc private func selectEntireDocument(_ sender: Any?) { super.selectAll(sender) }

    private func appendCodeCommands(_ menu: NSMenu, frame: MarkdownCodeLayout.Frame) {
        guard let source = textStorage?.mutableString else { return }
        let body = frame.content(in: source)
        let selection = selectedRange()
        let selected = selection.length > 0
        func add(_ title: String, _ action: CodeAction, _ enabled: Bool, _ key: String = "") {
            let item = NSMenuItem(title: title, action: #selector(runCodeCommand(_:)), keyEquivalent: key)
            item.target = self
            item.representedObject = CodeCommand(action: action, frame: frame, revision: codeRevision, selection: selection)
            item.isEnabled = enabled
            item.keyEquivalentModifierMask = action == .redo ? [.command, .shift] : .command
            menu.addItem(item)
        }
        add("撤销", .undo, canUndoDocumentEdit, "z")
        add("重做", .redo, canRedoDocumentEdit, "z")
        menu.addItem(.separator())
        add("剪切", .cut, selected && isEditable, "x")
        add("复制", .copy, selected, "c")
        add("粘贴", .paste, isEditable, "v")
        add("全选", .body, body.length > 0, "a")
        add("全选（含定界符）", .fence, true)
        menu.addItem(.separator())
        add("复制代码块内容", .copyBody, body.length > 0)
        if frame.supportsCodeIndentation {
            let safe = isEditable && frame.safeToIndent(source, body: body)
            add("为选中内容调整缩进", .indentSelection, safe && NSIntersectionRange(selection, body).length > 0)
            add("为整个代码块调整缩进", .indentAll, safe)
        }
    }

    @objc private func runCodeCommand(_ item: NSMenuItem) {
        guard item.isEnabled, let command = item.representedObject as? CodeCommand,
              command.revision == codeRevision, selectedRange() == command.selection,
              currentCodeFrame === command.frame, let source = textStorage?.mutableString else { return }
        let frame = command.frame
        switch command.action {
        case .undo: undo(item)
        case .redo: redo(item)
        case .cut: if isEditable { cut(item) }
        case .copy: copy(item)
        case .paste: if isEditable { paste(item) }
        case .body: selectAll(item)
        case .fence: restoreMarkdownSelection(anchor: frame.codeStart(0), end: NSMaxRange(frame.range))
        case .copyBody:
            let string = frame.visibleText(source, in: frame.content(in: source))
            let board = sourcePasteboard
            board.clearContents()
            if !board.setString(string, forType: .string) { NSSound.beep() }
        case .indentSelection, .indentAll:
            let selection = command.selection
            guard isEditable, let edit = frame.indent(source, selection: selection, selectedOnly: command.action == .indentSelection) else { return }
            let backward = trackedSourceAnchor(for: selection) == NSMaxRange(selection)
            if withSeparateUndoGroup(isolateEvent: true, {
                replaceSourceRange(edit.range, with: edit.text, selection: edit.selection)
            }) {
                rememberSourceAnchor(backward ? NSMaxRange(edit.selection) : edit.selection.location, in: edit.selection)
            }
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let selection = prepareSourceContextMenu(for: event)
        return sourceContextMenu(selection: selection, code: markdownHistory?.code.frame(at: convert(event.locationInWindow, from: nil)))
    }

    func prepareWindowContextMenu(for event: NSEvent) {
        _ = prepareSourceContextMenu(for: event)
    }

    func windowContextMenu(at point: NSPoint) -> NSMenu? {
        sourceContextMenu(selection: annotationRanges, code: markdownHistory?.code.frame(at: convert(point, from: nil)))
    }

    private func openSourceContextMenuFromKeyboard() -> Bool {
        guard hasSourceDocument, !hasMarkedText(), let window, window.firstResponder === self,
              !isHiddenOrHasHiddenAncestor else { return false }
        let viewport = visibleRect
        guard !viewport.isEmpty else { return false }

        let caret = NSRange(location: sourceContextCaret, length: 0)
        let screen = firstRect(forCharacterRange: caret, actualRange: nil)
        let box = convert(window.convertFromScreen(screen), from: nil)
        let point = NSPoint(x: min(max(box.minX, viewport.minX), viewport.maxX),
                            y: min(max(isFlipped ? box.maxY : box.minY, viewport.minY), viewport.maxY))
        sourceContextMenu(selection: annotationRanges, code: currentCodeFrame).popUp(positioning: nil, at: point, in: self)
        return true
    }

    private func prepareSourceContextMenu(for event: NSEvent) -> [NSRange] {
        userInteraction?(event)
        let point = convert(event.locationInWindow, from: nil)
        let selection = contextSelection(at: point)
        if !hasMarkedText(), let frame = markdownHistory?.code.frame(at: point) {
            window?.makeFirstResponder(self)
            if currentCodeFrame !== frame {
                clearAdditionalCarets()
                let index = min(NSMaxRange(frame.range), max(frame.range.location, characterIndexForInsertion(at: point)))
                setSelectedRange(NSRange(location: index, length: 0))
                return []
            }
        }
        return selection
    }

    func markdownTableContextMenu(at point: NSPoint) -> NSMenu {
        userInteraction?(nil)
        window?.makeFirstResponder(self)
        return sourceContextMenu(selection: contextSelection(at: convert(point, from: nil)))
    }

    func appendTableAnnotations(to menu: NSMenu, selection: MarkdownAnnotationSelection?, table: NSRange) {
        let targets = annotationDestinations?() ?? []
        let available = annotationAvailable?() == true
        AIAnnotationMenuItem.append(to: menu, fallback: "AI 圈点", targets: targets, enabled: available,
                                    target: self, action: #selector(annotateFromMenu(_:)),
                                    selection: selection)
        var parent = menu
        if targets.count > 1 {
            let item = menu.addItem(withTitle: "AI 圈点整表", action: nil, keyEquivalent: "")
            parent = NSMenu()
            parent.autoenablesItems = false
            item.submenu = parent
            item.isEnabled = available
        }
        AIAnnotationMenuItem.append(to: parent, fallback: "AI 圈点整表", targets: targets, enabled: available,
                                    target: self, action: #selector(annotateFromMenu(_:)), selection: [NSValue(range: table)])
        menu.addItem(.separator())
    }

    private func sourceContextMenu(selection: [NSRange], code: MarkdownCodeLayout.Frame? = nil) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        @discardableResult
        func item(_ title: String, _ action: Selector, enabled: Bool = true,
                  key: String = "", modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let result = NSMenuItem(title: title, action: action, keyEquivalent: key)
            result.target = self
            result.isEnabled = enabled
            result.keyEquivalentModifierMask = modifiers
            menu.addItem(result)
            return result
        }

        AIAnnotationMenuItem.append(to: menu, fallback: markdownHistory == nil ? "批注到当前会话" : "AI 圈点", targets: annotationDestinations?() ?? [],
                                    enabled: annotationAvailable?() == true, target: self,
                                    action: #selector(annotateFromMenu(_:)), selection: selection.map(NSValue.init(range:)))
        if let preview = previewTarget?() {
            let command = item(preview.open ? "显示已打开的预览" : "打开预览",
                               #selector(showPreviewFromMenu(_:)), enabled: preview.enabled)
            command.toolTip = preview.entry
            command.representedObject = preview
        }
        menu.addItem(.separator())
        if let code, currentCodeFrame === code {
            appendCodeCommands(menu, frame: code)
            return menu
        }
        item("撤销", #selector(undo(_:)), enabled: canUndoDocumentEdit, key: "z")
        item("重做", #selector(redo(_:)), enabled: canRedoDocumentEdit, key: "z", modifiers: [.command, .shift])
        menu.addItem(.separator())
        item("剪切", #selector(cut(_:)), enabled: canCutSourceLine || isEditable && !selection.isEmpty, key: "x")
        item("复制", #selector(copy(_:)), enabled: canCopySourceLine || !selection.isEmpty, key: "c")
        item("粘贴", #selector(paste(_:)), enabled: isEditable && (sourcePasteboard.availableType(from: [.string]) != nil || (canPasteRichMarkdown && sourcePasteboard.availableType(from: MarkdownPictureTransfer.types) != nil)), key: "v")
        item("全选", markdownHistory == nil ? #selector(selectAll(_:)) : #selector(selectEntireDocument(_:)), enabled: !string.isEmpty, key: "a")
        menu.addItem(.separator())
        let commands: [(String, SourceContextCommand)] = [
            ("切换注释", .comment), ("增加缩进", .indent), ("减少缩进", .outdent),
            ("查找", .find), ("替换", .replace), ("格式化文档", .format)
        ]
        for (title, command) in commands {
            item(title, #selector(runContextCommand(_:))).representedObject = command
        }
        return menu
    }

    private func contextSelection(at localPoint: NSPoint) -> [NSRange] {
        let ranges = annotationRanges
        guard !ranges.isEmpty, let manager = layoutManager, let container = textContainer else { return ranges }
        let point = NSPoint(x: localPoint.x - textContainerOrigin.x, y: localPoint.y - textContainerOrigin.y)
        for range in ranges {
            let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            var hit = false
            manager.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: glyphs, in: container) { rect, stop in
                if rect.contains(point) { hit = true; stop.pointee = true }
            }
            if hit { return ranges }
        }
        let location = sourceContextCaret
        clearAdditionalCarets()
        setSelectedRange(NSRange(location: location, length: 0))
        sourceSelectionAnchor = nil
        return []
    }

    private var sourceContextCaret: Int {
        let primary = selectedRange()
        let towardEnd = hasAdditionalCarets || trackedSourceAnchor(for: primary) == primary.location
        return towardEnd ? NSMaxRange(primary) : primary.location
    }

    func restoreMarkdownSelection(anchor: Int, end: Int) {
        guard max(anchor, end) <= string.utf16.count else { return }
        let range = NSRange(location: min(anchor, end), length: abs(end - anchor))
        window?.makeFirstResponder(self)
        setSelectedRange(range, affinity: end < anchor ? .upstream : .downstream, stillSelecting: false)
        rememberSourceAnchor(anchor, in: range)
        scrollRangeToVisible(NSRange(location: end, length: 0))
    }

    private func trackedSourceAnchor(for selection: NSRange) -> Int? {
        sourceSelectionAnchor?.range == selection ? sourceSelectionAnchor?.offset : nil
    }

    private func rememberSourceAnchor(_ offset: Int, in selection: NSRange) {
        // The text view reports an ordered range; keep the fixed edge for context-menu commands.
        if selection.length > 0, offset == selection.location || offset == NSMaxRange(selection) {
            sourceSelectionAnchor = (selection, offset)
        } else {
            sourceSelectionAnchor = nil
        }
    }

    private var canUndoDocumentEdit: Bool { isEditable && (documentUndo.canUndo || markdownHistory?.pendingTableEdit == true) }
    private var canRedoDocumentEdit: Bool { isEditable && (markdownHistory?.pendingTableRedoAvailability ?? documentUndo.canRedo) }

    @objc private func undo(_ sender: Any?) {
        if canUndoDocumentEdit, markdownHistory?.performHistory(redo: false) != true { documentUndo.undo() }
    }

    @objc private func redo(_ sender: Any?) {
        if canRedoDocumentEdit, markdownHistory?.performHistory(redo: true) != true { documentUndo.redo() }
    }

    @objc private func showPreviewFromMenu(_ item: NSMenuItem) {
        guard let previous = item.representedObject as? SourceEditor.PreviewTarget,
              let current = previewTarget?(), current.enabled, current.source == previous.source,
              current.entry == previous.entry else { return }
        showPreview?(current.source)
    }

    @objc private func runContextCommand(_ item: NSMenuItem) {
        if let command = item.representedObject as? SourceContextCommand { contextCommand?(command) }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isAnnotationMarking { addCursorRect(visibleRect, cursor: .crosshair) }
    }

    @objc private func annotateFromMenu(_ item: NSMenuItem) {
        let id = (item as? AIAnnotationMenuItem)?.conversationID
        if let id, annotationDestinations?().contains(where: { $0.id == id }) != true { return }
        annotationDestinationID = id
        defer { if !isAnnotationMarking { annotationDestinationID = nil } }
        if let selected = item.representedObject as? MarkdownAnnotationSelection {
            guard let range = selected.resolve() else { return }
            annotate?([range])
        } else {
            annotate?((item.representedObject as? [NSValue])?.map(\.rangeValue) ?? [])
        }
    }

    private func annotateMarkedSelection() {
        guard isAnnotationMarking, !annotationRanges.isEmpty else { return }
        annotate?(annotationRanges)
    }

    override func otherMouseDragged(with event: NSEvent) {
        if caretGesture != nil { moveCaretGesture(event) } else { super.otherMouseDragged(with: event) }
    }

    override func otherMouseUp(with event: NSEvent) {
        if caretGesture != nil { endCaretGesture(event) } else { super.otherMouseUp(with: event) }
    }

    override func insertCommitted(_ value: Any, replacementRange: NSRange) {
        let text = (value as? NSAttributedString)?.string ?? (value as? String)
        if let composition, let text,
           replacementRange.location == NSNotFound || replacementRange == markedRange() || replacementRange == selectedRange() {
            restorePrecomposition(composition)
            if !text.isEmpty { editAdditionalCarets(.insert(text, pair: false)) }
        } else if hasAdditionalCarets, replacementRange.location == NSNotFound || replacementRange == selectedRange(), let text {
            editAdditionalCarets(.insert(text, pair: true))
        } else {
            clearAdditionalCarets()
            if let text, replacementRange.location == NSNotFound || replacementRange == selectedRange() {
                if text.utf16.count > 1, currentCodeFrame?.continuation.isEmpty == false,
                   performMarkdownEdit({ $0.insertNestedCode(text) }) { return }
                if writeMarkdownParagraph(text) { return }
            }
            if let text, text == typedSourceDelimiter, (replacementRange.location == NSNotFound || replacementRange == selectedRange()),
               (insertMarkdownDelimiter(text) || insertSourceDelimiter(text)) { return }
            // A Markdown command can finish the typing group before AppKit closes
            // its event. Resume on the next real input so Undo never sees an empty step.
            if resumeTypingGroup {
                resumeTypingGroup = false
                if documentUndo.groupsByEvent && documentUndo.groupingLevel == 0 {
                    documentUndo.beginUndoGrouping()
                    if documentUndo.groupingLevel > 1 { documentUndo.endUndoGrouping() }
                }
            }
            super.insertCommitted(value, replacementRange: replacementRange)
        }
    }

    private func insertMarkdownDelimiter(_ value: String) -> Bool {
        guard let markdownHistory, isEditable, let key = value.utf16.first,
              let edit = markdownPosition()?.pair(key, inlines: markdownHistory.inputInlines) else { return false }
        let selection = selectedRange()
        let reverse = trackedSourceAnchor(for: selection) == NSMaxRange(selection)
        if let replacement = edit.replacement {
            guard replaceSourceRange(selection, with: replacement, selection: edit.result) else { return false }
            rememberSourceAnchor(reverse ? NSMaxRange(edit.result) : edit.result.location, in: edit.result)
        } else {
            setSelectedRange(edit.result)
            scrollRangeToVisible(edit.result)
        }
        return true
    }

    private func insertSourceDelimiter(_ value: String) -> Bool {
        guard usesTeXCompletion, isEditable, !hasMarkedText(), !isProvisionalComposition else { return false }
        let selection = selectedRange()
        let caret = trackedSourceAnchor(for: selection) == NSMaxRange(selection) ? selection.location : NSMaxRange(selection)
        guard let edit = delimiterInsertion(value, source: string as NSString, selection: selection,
                                            contextOffset: caret, canSkip: true) else { return false }
        let next = NSRange(location: selection.location + 1, length: edit.isEmpty ? 0 : selection.length)
        if edit.isEmpty {
            setSelectedRange(next)
            scrollRangeToVisible(next)
        } else if withSeparateUndoGroup(isolateEvent: true, { replaceSourceRange(selection, with: edit, selection: next) }) {
            rememberSourceAnchor(next.location, in: next)
        }
        return true
    }

    override func setMarkedText(_ value: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if composition == nil, let primary = carets.last,
           replacementRange.location == NSNotFound || replacementRange == primary.range {
            composition = CaretComposition(carets: carets, primaryText: (string as NSString).substring(with: primary.range))
            carets.removeAll()
            needsDisplay = true
        }
        guard let composition else {
            clearAdditionalCarets()
            super.setMarkedText(value, selectedRange: selectedRange, replacementRange: replacementRange)
            return
        }
        let text = (value as? NSAttributedString)?.string ?? (value as? String)
        if text?.isEmpty == true {
            restorePrecomposition(composition)
            return
        }
        documentUndo.disableUndoRegistration()
        defer { documentUndo.enableUndoRegistration() }
        super.setMarkedText(value, selectedRange: selectedRange, replacementRange: replacementRange)
    }

    override func unmarkText() {
        guard let composition, !restoringNativeComposition else {
            let marked = hasMarkedText()
            super.unmarkText()
            if marked { compositionEnded?() }
            return
        }
        let marked = markedRange()
        guard marked.location != NSNotFound else { restorePrecomposition(composition); return }
        let candidate = (string as NSString).substring(with: marked)
        let text = acceptsCurrencyInput ? CurrencyInput.converted(candidate) ?? candidate : candidate
        restorePrecomposition(composition)
        if !text.isEmpty { editAdditionalCarets(.insert(text, pair: false)) }
    }

    private func crossCodePrefix(back: Bool, deleting: Bool) -> Bool {
        guard selectedRange().length == 0, let frame = currentCodeFrame, !frame.continuation.isEmpty,
              let source = textStorage?.mutableString else { return false }
        let caret = selectedRange().location
        let line = source.lineRange(for: selectedRange())
        let start = back ? line.location : NSMaxRange(line)
        guard start > frame.range.location, start < NSMaxRange(frame.range),
              let prefix = frame.hiddenPrefix(at: start), prefix.length > 0 else { return false }
        var previous = 0
        source.getLineStart(nil, end: nil, contentsEnd: &previous, for: NSRange(location: start - 1, length: 0))
        let next = NSMaxRange(prefix)
        guard caret == (back ? next : previous) else { return false }
        if deleting {
            guard isEditable else { return false }
            applyMarkdownEdit(MarkdownEdit(NSRange(location: previous, length: next - previous), ""))
        } else {
            setSelectedRange(NSRange(location: back ? previous : next, length: 0))
        }
        return true
    }

    override func deleteBackward(_ sender: Any?) {
        if crossCodePrefix(back: true, deleting: true) { return }
        if hasAdditionalCarets { editAdditionalCarets(.backward); return }
        if let markdownHistory, performMarkdownEdit({ $0.removePair(inlines: markdownHistory.inputInlines) ?? $0.quoteBackspace() ?? $0.join(back: true) }) { return }
        let selection = selectedRange()
        guard usesTeXCompletion, isEditable, !hasMarkedText(), !isProvisionalComposition, selection.length == 0,
              let range = delimiterDeletion(source: string as NSString, at: selection.location) else {
            super.deleteBackward(sender)
            return
        }
        _ = withSeparateUndoGroup(isolateEvent: true) {
            replaceSourceRange(range, with: "", selection: NSRange(location: range.location, length: 0))
        }
    }

    override func deleteForward(_ sender: Any?) {
        if crossCodePrefix(back: false, deleting: true) { return }
        if hasAdditionalCarets { editAdditionalCarets(.forward); return }
        if !performMarkdownEdit({ $0.join(back: false) }) { super.deleteForward(sender) }
    }

    override func insertNewline(_ sender: Any?) {
        if hasAdditionalCarets {
            editAdditionalCarets(.newline)
        } else if isMarkdownDocument, isEditable, !hasMarkedText(), !isProvisionalComposition {
            if let markdownHistory, let source = textStorage?.mutableString, selectedRange().location > 0,
               source.character(at: selectedRange().location - 1) == 124 {
                let offset = selectedRange().location
                let line = source.lineRange(for: NSRange(location: offset - 1, length: 0))
                let newline = lineDelimiter(at: offset - 1, in: source)
                    ?? (line.location > 0 ? lineDelimiter(at: line.location - 1, in: source) : nil)
                    ?? Self.sourceClipboardNewline
                if markdownHistory.completeTableHeader(at: selectedRange(), newline: newline) { return }
            }
            if markdownHistory == nil, selectedRange().length == 0,
               let edit = markdownPosition(allowSourceMode: true)?.completeDisplay(sourceMode: true) {
                applyMarkdownEdit(edit)
                return
            }
            if !performMarkdownEdit({ $0.codeReturn(editor: markdownHistory?.codeEditor) ?? $0.enter(soft: false, inlines: markdownHistory?.inputInlines ?? []) }) { insertMarkdownLineBreak() }
        } else {
            super.insertNewline(sender)
        }
    }

    private func markdownPosition(forMovement: Bool = false, allowSourceMode: Bool = false) -> MarkdownEditing? {
        let presentation = markdownHistory
        guard presentation != nil || allowSourceMode, !hasAdditionalCarets, !hasMarkedText(), !isProvisionalComposition,
              let source = textStorage?.mutableString else { return nil }
        let selection = selectedRange()
        if forMovement, let presentation {
            return MarkdownEditing(source, selection, blocks: presentation.atomicBlocks, newline: "")
        }
        let line = source.lineRange(for: NSRange(location: selection.location, length: 0))
        let newline = lineDelimiter(at: selection.location, in: source)
            ?? (line.location > 0 ? lineDelimiter(at: line.location - 1, in: source) : nil)
            ?? Self.sourceClipboardNewline
        return MarkdownEditing(source, selection, blocks: presentation?.atomicBlocks ?? [], newline: newline,
                               drafts: presentation?.drafts ?? .init(), quotedRows: presentation?.quotedRows ?? [:])
    }

    func snapMarkdownCaret() {
        guard let target = markdownPosition(forMovement: true)?.snappedCaret() else { return }
        setSelectedRange(NSRange(location: target, length: 0))
    }

    private func movePastMarkdownGap(back: Bool) -> Bool {
        guard markdownHistory != nil, let source = textStorage?.mutableString else { return false }
        let boundary = selectedRange().location - (back ? 1 : 0)
        guard boundary >= 0, boundary < source.length else { return false }
        let unit = source.character(at: boundary)
        guard unit == 10 || unit == 13, let target = markdownPosition(forMovement: true)?.crossParagraph(back: back) else { return false }
        let range = NSRange(location: target, length: 0)
        setSelectedRange(range)
        scrollRangeToVisible(range)
        return true
    }

    override func moveLeft(_ sender: Any?) {
        if !crossCodePrefix(back: true, deleting: false), !movePastMarkdownGap(back: true) { super.moveLeft(sender) }
    }

    override func moveRight(_ sender: Any?) {
        if !crossCodePrefix(back: false, deleting: false), !movePastMarkdownGap(back: false) { super.moveRight(sender) }
    }

    // TextKit remembers the preferred x coordinate across consecutive vertical moves.
    private func moveVertically(_ move: () -> Void) {
        let skip = markdownHistory != nil && selectedRange().length == 0 && !hasMarkedText()
        move()
        guard skip else { return }
        for _ in 0..<2 {
            guard markdownPosition(forMovement: true)?.snappedCaret() != nil else { return }
            let previous = selectedRange()
            move()
            if selectedRange() == previous { break }
        }
    }

    override func moveUp(_ sender: Any?) { moveVertically { super.moveUp(sender) } }
    override func moveDown(_ sender: Any?) { moveVertically { super.moveDown(sender) } }

    private func writeMarkdownParagraph(_ text: String) -> Bool {
        guard markdownHistory != nil, isEditable, !text.isEmpty, !hasMarkedText(), !isProvisionalComposition,
              !hasAdditionalCarets, selectedRange().length == 0, let source = textStorage?.mutableString else { return false }
        let offset = selectedRange().location
        if let exit = listExit, offset == exit.offset, offset == source.length {
            applyMarkdownEdit(exit.insertion(text))
            return true
        }
        // Ordinary typing within a line must not rescan the surrounding blocks.
        guard offset == 0 || [10, 13].contains(source.character(at: offset - 1)),
              offset == source.length || [10, 13].contains(source.character(at: offset)),
              let edit = markdownPosition()?.insertBesideFence(text) else { return false }
        applyMarkdownEdit(edit)
        return true
    }

    private func performMarkdownEdit(_ action: (MarkdownEditing) -> MarkdownEdit?) -> Bool {
        guard isEditable, let position = markdownPosition(), let edit = action(position) else { return false }
        applyMarkdownEdit(edit)
        return true
    }

    private func applyMarkdownEdit(_ edit: MarkdownEdit) {
        if edit.range.length > 0 || !edit.text.isEmpty {
            let pending = documentUndo.groupsByEvent && documentUndo.groupingLevel == 1
            _ = withSeparateUndoGroup(isolateEvent: true) {
                replaceSourceRange(edit.range, with: edit.text, selection: NSRange(location: edit.caret, length: 0),
                                   restoringListExit: edit.listExit)
            }
            if pending { resumeTypingGroup = true }
        }
    }

    private func insertMarkdownLineBreak() {
        let source = string as NSString
        let selection = selectedRange()
        let start = selection.location
        let end = NSMaxRange(selection)
        let first = source.lineRange(for: NSRange(location: start, length: 0)).location
        let indentEnd = endOfIndentation(in: source, from: first, through: start)
        let suffixEnd = endOfIndentation(in: source, from: end, through: source.length)
        let caretLine = source.lineRange(for: NSRange(location: end, length: 0))
        let delimiter = lineDelimiter(at: end, in: source)
            ?? (caretLine.location > 0 ? lineDelimiter(at: caretLine.location - 1, in: source) : nil)
            ?? Self.sourceClipboardNewline
        let indent = source.substring(with: NSRange(location: first, length: indentEnd - first))
        let replacement = delimiter + indent
        let historySelections: (undo: NSRange, redo: NSRange)? = selection.length > 0
            ? (selection, NSRange(location: start, length: delimiter.utf16.count))
            : nil
        _ = withSeparateUndoGroup {
            // The whitespace after the break becomes the new line's indentation.
            replaceSourceRange(NSRange(location: start, length: suffixEnd - start), with: replacement,
                               selection: NSRange(location: start + replacement.utf16.count, length: 0),
                               historySelections: historySelections)
        }
    }

    func withSeparateUndoGroup<T>(isolateEvent: Bool = false, _ change: () -> T) -> T {
        breakUndoCoalescing()
        // Close the automatic typing group before registering this independent input.
        let separateUndoGroup = documentUndo.groupsByEvent && documentUndo.groupingLevel <= 1
        if separateUndoGroup {
            if documentUndo.groupingLevel == 1 { documentUndo.endUndoGrouping() }
            // Table edits finish inside the cell's input event. Seal their group before body typing.
            if isolateEvent { documentUndo.groupsByEvent = false }
            documentUndo.beginUndoGrouping()
        }
        defer {
            if separateUndoGroup {
                documentUndo.endUndoGrouping()
                if isolateEvent { documentUndo.groupsByEvent = true }
            }
        }
        return change()
    }

    private func endOfIndentation(in source: NSString, from start: Int, through end: Int) -> Int {
        var offset = start
        while offset < end {
            let unit = source.character(at: offset)
            guard unit == 32 || unit == 9 else { break }
            offset += 1
        }
        return offset
    }

    override func copy(_ sender: Any?) {
        if let frame = currentCodeFrame, !frame.continuation.isEmpty, selectedRange().length > 0,
           let source = textStorage?.mutableString {
            let board = sourcePasteboard
            board.clearContents()
            _ = board.setString(frame.visibleText(source, in: selectedRange()), forType: .string)
        } else if canCopySourceLine { _ = writeSourceLine() }
        else if hasAdditionalCarets { _ = copyCaretRanges() }
        else { super.copy(sender) }
    }

    override func cut(_ sender: Any?) {
        if isEditable, currentCodeFrame?.continuation.isEmpty == false, selectedRange().length > 0 {
            copy(sender)
            applyMarkdownEdit(MarkdownEdit(selectedRange(), ""))
            return
        }
        if !hasAdditionalCarets {
            guard canCutSourceLine else { super.cut(sender); return }
            if let line = writeSourceLine(), isEditable, line.length > 0 {
                replaceSourceRange(line, with: "", selection: NSRange(location: line.location, length: 0))
            }
            return
        }
        guard isEditable, let ranges = copyCaretRanges() else { return }
        setCarets(ranges)
        editAdditionalCarets(.insert("", pair: false))
    }

    private var canPasteRichMarkdown: Bool {
        markdownHistory != nil && isEditable && !hasMarkedText() && !isProvisionalComposition &&
            !hasAdditionalCarets && window?.firstResponder === self
    }

    private func pasteRichMarkdown(_ board: NSPasteboard) -> Bool {
        guard canPasteRichMarkdown, board.availableType(from: MarkdownPictureTransfer.types) != nil,
              let presentation = markdownHistory, let layout = presentation.verifiedLayout else { return false }
        let range = selectedRange(), version = codeRevision, path = presentation.sourcePath
        guard path.hasPrefix("/"), layout.allowsRichPaste(range, source: string as NSString, dropping: false) else { return false }
        func current() -> Bool {
            canPasteRichMarkdown && markdownHistory === presentation && presentation.sourcePath == path &&
                codeRevision == version && selectedRange() == range
        }
        do {
            let markdown: String
            if board.availableType(from: [.fileURL]) != nil {
                guard let files = MarkdownPictureTransfer.files(board),
                      let refs = MarkdownPictureTransfer.references(files) else { return false }
                markdown = refs.joined()
            } else {
                if board.availableType(from: [.html]) != nil {
                    let hasText = board.availableType(from: [.string]) != nil
                    let html = board.string(forType: .html) ?? ""
                    let fragment = try? presentation.codeEditor?.importHTML(html, hasText: hasText)
                    guard current() else { return true }
                    if let text = fragment?.text {
                        guard let edit = markdownPosition()?.htmlPaste(text, edges: fragment?.blocks, layout: layout) else {
                            return false
                        }
                        let caret = NSRange(location: edit.caret, length: 0)
                        return withSeparateUndoGroup(isolateEvent: true) {
                            replaceSourceRange(edit.range, with: edit.text, selection: caret, historySelections: (range, caret))
                        }
                    }
                    if hasText { return false }
                    if fragment?.mixed != false {
                        presentation.onError?("无法完整粘贴这段图文。请分开复制文字和图片。")
                        return true
                    }
                    if board.availableType(from: [.png, .tiff]) == nil { return false }
                }
                guard let data = board.data(forType: .png) ?? board.data(forType: .tiff),
                      let image = NSBitmapImageRep(data: data),
                      let png = image.representation(using: .png, properties: [:]) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                guard current() else { return true }
                markdown = try MarkdownPictureTransfer.save(png, beside: path)
            }
            guard current() else { return true }
            if !writeMarkdownParagraph(markdown) {
                insertPicture(markdown, range: range, inside: false)
            }
        } catch {
            presentation.onError?("无法粘贴图片，" + error.localizedDescription)
        }
        return true
    }

    @discardableResult
    private func insertPicture(_ value: String, range: NSRange, inside: Bool) -> Bool {
        let caret = NSRange(location: range.location + value.utf16.count - (inside ? 1 : 0), length: 0)
        return withSeparateUndoGroup(isolateEvent: true) {
            replaceSourceRange(range, with: value, selection: caret, historySelections: (selectedRange(), caret))
        }
    }

    private var dropCaret: NSRect? {
        didSet {
            if dropCaret != oldValue {
                if let oldValue { setNeedsDisplay(oldValue) }
                if let dropCaret { setNeedsDisplay(dropCaret) }
            }
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        pictureDrag(sender) ?? super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        pictureDrag(sender) ?? super.draggingUpdated(sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        dropCaret = nil
        super.draggingExited(sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if let effect = pictureDrag(sender) { return !effect.isEmpty }
        return super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { dropCaret = nil }
        if let effect = pictureDrag(sender, commit: true) { return !effect.isEmpty }
        return super.performDragOperation(sender)
    }

    private func pictureDrag(_ sender: NSDraggingInfo, commit: Bool = false) -> NSDragOperation? {
        pictureDrag(sender.draggingPasteboard, point: convert(sender.draggingLocation, from: nil),
                    mask: sender.draggingSourceOperationMask, commit: commit)
    }

    private func pictureDrag(_ board: NSPasteboard, point: NSPoint, mask: NSDragOperation, commit: Bool) -> NSDragOperation? {
        guard isMarkdownDocument, board.availableType(from: MarkdownPictureTransfer.dragTypes) != nil,
              let files = MarkdownPictureTransfer.files(board) else { dropCaret = nil; return nil }
        let effect: NSDragOperation = mask.contains(.link) ? .link : mask.intersection(.copy)
        guard !effect.isEmpty, visibleRect.contains(point), isEditable, !hasMarkedText(), !isProvisionalComposition,
              markdownHistory == nil || markdownHistory?.verifiedLayout != nil else { dropCaret = nil; return [] }
        let layout = markdownHistory?.verifiedLayout
        let source = string as NSString
        let offset = characterIndexForInsertion(at: point)
        let range = NSRange(location: offset, length: 0)
        guard offset <= source.length, layout?.allowsRichPaste(range, source: source, dropping: true) != false else {
            dropCaret = nil
            return []
        }
        if !commit {
            if let window {
                let rect = convert(window.convertFromScreen(firstRect(forCharacterRange: range, actualRange: nil)), from: nil)
                dropCaret = NSRect(x: rect.minX - 1.5, y: rect.midY - 10, width: 3, height: 20)
            }
            return effect
        }
        dropCaret = nil
        guard let refs = MarkdownPictureTransfer.references(files), let first = refs.first,
              window?.makeFirstResponder(self) == true else { return [] }
        let newline = lineDelimiter(at: offset, in: source) ?? lineDelimiter(at: 0, in: source) ?? "\n"
        var end = refs.count > 1 ? MarkdownEditorLayout.pictureParagraphEnd(offset, source: source, blocks: layout?.blocks ?? []) : offset
        clearAdditionalCarets()
        setSelectedRange(range)
        guard insertPicture(first, range: range, inside: true) else { return [] }
        end += first.utf16.count
        for ref in refs.dropFirst() {
            let extra = newline + newline + ref
            guard insertPicture(extra, range: NSRange(location: end, length: 0), inside: true) else { break }
            end += extra.utf16.count
        }
        return effect
    }

    override func paste(_ sender: Any?) {
        if currentCodeFrame?.continuation.isEmpty == false, let text = sourcePasteboard.string(forType: .string),
           performMarkdownEdit({ $0.insertNestedCode(text) }) { return }
        if canPasteRichMarkdown, let presentation = markdownHistory, let parser = presentation.codeEditor,
           let layout = presentation.verifiedLayout, let value = sourcePasteboard.string(forType: .string),
           let edit = MarkdownTableTransfer.paste(value, at: selectedRange(), in: string as NSString,
                                                  layout: layout, parser: parser) {
            applyMarkdownEdit(edit)
            return
        }
        if pasteRichMarkdown(sourcePasteboard) { return }
        guard hasAdditionalCarets else {
            if let layout = markdownHistory?.verifiedLayout, let value = sourcePasteboard.string(forType: .string),
               !value.isEmpty, performMarkdownEdit({ $0.inlineInput(value, inlines: layout.inlines) }) { return }
            if pasteSourceLineIfPresent() { return }
            if markdownHistory != nil, let value = sourcePasteboard.string(forType: .string),
               performMarkdownEdit({ $0.pasteQuoted(value) }) { return }
            if canPasteRichMarkdown, let value = sourcePasteboard.string(forType: .string), !value.isEmpty {
                if writeMarkdownParagraph(value) { return }
                let range = selectedRange()
                if range.length > 0 || value.contains("![") {
                    let source = string as NSString
                    let line = source.lineRange(for: NSRange(location: range.location, length: 0))
                    let delimiter = lineDelimiter(at: range.location, in: source)
                        ?? (line.location > 0 ? lineDelimiter(at: line.location - 1, in: source) : nil)
                    let text = delimiter.map { normalizedSourceNewlines(value, delimiter: $0) } ?? value
                    let caret = NSRange(location: range.location + text.utf16.count, length: 0)
                    _ = withSeparateUndoGroup(isolateEvent: true) {
                        replaceSourceRange(range, with: text, selection: caret, historySelections: (range, caret))
                    }
                    return
                }
            }
            super.paste(sender)
            return
        }
        if let value = NSPasteboard.general.string(forType: .string) { editAdditionalCarets(.insert(value, pair: false)) }
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)), canPasteRichMarkdown, sourcePasteboard.availableType(from: MarkdownPictureTransfer.types) != nil { return true }
        if item.action == #selector(undo(_:)) { return canUndoDocumentEdit }
        if item.action == #selector(redo(_:)) { return canRedoDocumentEdit }
        if item.action == #selector(copy(_:)), canCopySourceLine { return true }
        if item.action == #selector(cut(_:)), canCutSourceLine { return true }
        return super.validateUserInterfaceItem(item)
    }

    private var canCopySourceLine: Bool {
        hasSourceDocument && isSelectable && !hasMarkedText() && selectedRange().length == 0 && carets.allSatisfy(\.isEmpty)
    }

    private var canCutSourceLine: Bool {
        canCopySourceLine && (!hasAdditionalCarets || isEditable)
    }

    private func writeSourceLine() -> NSRange? {
        let source = string as NSString
        var start = 0
        var end = 0
        var contentEnd = 0
        source.getLineStart(&start, end: &end, contentsEnd: &contentEnd, for: selectedRange())
        let line = NSRange(location: start, length: end - start)
        let contents = source.substring(with: NSRange(location: start, length: contentEnd - start))
        let text = end == contentEnd ? contents : contents + Self.sourceClipboardNewline
        let item = NSPasteboardItem()
        guard item.setString(text, forType: .string), item.setData(Data([1]), forType: Self.sourceLineType) else { return nil }
        let pasteboard = sourcePasteboard
        pasteboard.clearContents()
        return pasteboard.writeObjects([item]) ? line : nil
    }

    private func pasteSourceLineIfPresent() -> Bool {
        guard hasSourceDocument, !hasMarkedText(), !hasAdditionalCarets else { return false }
        guard let item = sourcePasteboard.pasteboardItems?.first(where: { $0.types.contains(Self.sourceLineType) }) else { return false }
        guard isEditable, let text = item.string(forType: .string), !text.isEmpty else { return true }
        let selection = selectedRange()
        let source = string as NSString
        let caret = NSMaxRange(selection)
        let line = source.lineRange(for: NSRange(location: caret, length: 0))
        let previousDelimiter = line.location > 0 ? lineDelimiter(at: line.location - 1, in: source) : nil
        let delimiter = lineDelimiter(at: caret, in: source) ?? previousDelimiter ?? Self.sourceClipboardNewline
        let inserted = normalizedSourceNewlines(text, delimiter: delimiter).replacingOccurrences(of: "\t", with: "  ")
        let start = line.location
        let length = inserted.utf16.count
        let lower = selection.location >= start ? selection.location + length : selection.location
        let upper = caret > start || selection.length == 0 ? caret + length : caret
        replaceSourceRange(NSRange(location: start, length: 0), with: inserted,
                           selection: NSRange(location: lower, length: upper - lower))
        return true
    }

    private func lineDelimiter(at offset: Int, in source: NSString) -> String? {
        var end = 0
        var contentEnd = 0
        source.getLineStart(nil, end: &end, contentsEnd: &contentEnd, for: NSRange(location: offset, length: 0))
        return end > contentEnd ? source.substring(with: NSRange(location: contentEnd, length: end - contentEnd)) : nil
    }

    private func normalizedSourceNewlines(_ text: String, delimiter: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\n", with: delimiter)
    }

    @discardableResult
    func replaceSourceRange(_ range: NSRange, with text: String, selection: NSRange,
                            historySelections: (undo: NSRange, redo: NSRange)? = nil, revealSelection: Bool = true,
                            restoringListExit: MarkdownEdit.ListExit? = nil, restoringAnchor: Int? = nil) -> Bool {
        let previousExit = listExit
        guard let storage = textStorage else { return false }
        let previous = (storage.string as NSString).substring(with: range)
        let previousSelection = historySelections?.undo ?? selectedRange()
        // NSTextView orders selection endpoints. Save the fixed edge independently
        // so undo also restores the direction of a backwards replacement.
        let previousAnchor = markdownHistory != nil && previousSelection.length > 0
            ? trackedSourceAnchor(for: previousSelection) ?? previousSelection.location : nil
        breakUndoCoalescing()
        // NSTextView's default undo selects the restored text. Keep the original caret and selection.
        documentUndo.disableUndoRegistration()
        let canEdit = shouldChangeText(in: range, replacementString: text)
        documentUndo.enableUndoRegistration()
        guard canEdit else { return false }
        let replacement = NSRange(location: range.location, length: text.utf16.count)
        documentUndo.registerUndo(withTarget: self) { editor in
            MainActor.assumeIsolated {
                editor.replaceSourceRange(replacement, with: previous, selection: previousSelection,
                                          historySelections: historySelections.map { ($0.redo, $0.undo) }, revealSelection: revealSelection,
                                          restoringListExit: previousExit, restoringAnchor: previousAnchor)
            }
        }
        storage.replaceCharacters(in: range, with: text)
        let reverse = restoringAnchor == NSMaxRange(selection) && selection.length > 0
        setSelectedRange(selection, affinity: reverse ? .upstream : .downstream, stillSelecting: false)
        didChangeText()
        if let restoringAnchor { rememberSourceAnchor(restoringAnchor, in: selection) }
        listExit = markdownHistory == nil ? nil : restoringListExit
        if revealSelection {
            scrollRangeToVisible(selection)
            if let markdownHistory, selection.length == 0, text.contains("![") {
                markdownHistory.revealAfterPaste(selection.location)
            }
        }
        breakUndoCoalescing()
        return true
    }

    override func didChangeText() {
        markdownClick = nil
        codeRevision &+= 1
        listExit = nil
        sourceSelectionAnchor = nil
        if !applyingCaretEdit, !isProvisionalComposition { clearAdditionalCarets() }
        super.didChangeText()
    }

    func highlightSourceLine(_ range: NSRange?, color: NSColor?) {
        guard range != highlightedSourceLine || color != sourceLineBackground else { return }
        let visible = visibleRect
        let previous = sourceLineRectangle(in: visible)
        highlightedSourceLine = range
        sourceLineBackground = color
        if let previous { setNeedsDisplay(previous, avoidAdditionalLayout: true) }
        if let current = sourceLineRectangle(in: visible) { setNeedsDisplay(current, avoidAdditionalLayout: true) }
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        markdownHistory?.code.background(rect)
        guard let sourceLineBackground, let highlight = sourceLineRectangle(in: rect) else { return }
        sourceLineBackground.setFill()
        highlight.fill()
    }

    private func sourceLineRectangle(in area: NSRect) -> NSRect? {
        guard let line = highlightedSourceLine, !area.isEmpty, let layoutManager, let textContainer else { return nil }
        let origin = textContainerOrigin
        var row = NSRect.null
        if line.length == 0 {
            row = layoutManager.extraLineFragmentRect
        } else {
            let verticalBand = NSRect(x: 0, y: area.minY - origin.y, width: 1, height: area.height)
            let glyphs = layoutManager.glyphRange(forBoundingRectWithoutAdditionalLayout: verticalBand, in: textContainer)
            layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, range, stop in
                let offset = layoutManager.characterIndexForGlyph(at: range.location)
                if offset >= NSMaxRange(line) { stop.pointee = true }
                if NSLocationInRange(offset, line) { row = row.union(fragment) }
            }
        }
        guard row.height > 0 else { return nil }
        let highlight = NSRect(x: area.minX, y: row.minY + origin.y, width: area.width, height: row.height).intersection(area)
        return highlight.isEmpty ? nil : highlight
    }

    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        var box = rect
        if let bottom = markdownHistory?.previewCaretBottom, rect.minY < bottom {
            box.size.height = min(rect.height, bottom - rect.minY)
        }
        super.drawInsertionPoint(in: box, color: color, turnedOn: flag)
    }

    override func draw(_ dirtyRect: NSRect) {
        markdownHistory?.code.prepareColors(dirtyRect)
        super.draw(dirtyRect)
        markdownHistory?.code.foreground(dirtyRect)
        drawMarkdownObjects?(dirtyRect)
        if let dropCaret { NSColor.controlAccentColor.setFill(); dropCaret.fill() }
        guard hasAdditionalCarets, let layoutManager, let textContainer else { return }
        let origin = textContainerOrigin
        let tint = (selectedTextAttributes[.backgroundColor] as? NSColor ?? .selectedTextBackgroundColor).withAlphaComponent(0.32)
        let containerRect = dirtyRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let visibleGlyphs = layoutManager.glyphRange(forBoundingRect: containerRect, in: textContainer)
        let visibleCharacters = layoutManager.characterRange(forGlyphRange: visibleGlyphs, actualGlyphRange: nil)
        for (index, caret) in carets.enumerated() {
            guard visibleGlyphs.length == 0 || (caret.range.location <= NSMaxRange(visibleCharacters)
                && NSMaxRange(caret.range) >= visibleCharacters.location) else { continue }
            if caret.range.length > 0, index != carets.count - 1 {
                let glyphs = layoutManager.glyphRange(forCharacterRange: caret.range, actualCharacterRange: nil)
                tint.setFill()
                layoutManager.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: glyphs, in: textContainer) { rect, _ in
                    rect.offsetBy(dx: origin.x, dy: origin.y).intersection(dirtyRect).fill()
                }
            }
            guard caret.range.length == 0 || caret.endPadding > 0 else { continue }
            let insertion = insertionPosition(at: NSMaxRange(caret.range))
            let x = insertion.x + CGFloat(caret.padding) * spaceWidth
            let width = CGFloat(caret.endPadding - caret.padding) * spaceWidth
            if width > 0 {
                tint.setFill()
                NSRect(x: x, y: insertion.y, width: width, height: insertion.height).intersection(dirtyRect).fill()
            } else if index != carets.count - 1 || caret.padding > 0 {
                insertionPointColor.setFill()
                NSRect(x: x, y: insertion.y, width: 1.5, height: insertion.height).intersection(dirtyRect).fill()
            }
        }
    }

    override func becomeFirstResponder() -> Bool {
        let allowed = super.becomeFirstResponder()
        if allowed { DispatchQueue.main.async { [weak self] in self?.markdownFocusChanged?() } }
        return allowed
    }

    override func resignFirstResponder() -> Bool {
        let allowed = super.resignFirstResponder()
        if allowed { DispatchQueue.main.async { [weak self] in self?.markdownFocusChanged?() } }
        return allowed
    }

    func clearAdditionalCarets() {
        if let composition, !restoringNativeComposition { restorePrecomposition(composition) }
        guard hasAdditionalCarets || caretGesture != nil else { return }
        carets.removeAll()
        caretGesture = nil
        needsDisplay = true
    }

    private func restorePrecomposition(_ pending: CaretComposition) {
        restoringNativeComposition = true
        documentUndo.disableUndoRegistration()
        let marked = markedRange()
        if marked.location != NSNotFound {
            super.insertCommitted(pending.primaryText, replacementRange: marked)
        } else {
            super.unmarkText()
        }
        documentUndo.enableUndoRegistration()
        restoringNativeComposition = false
        composition = nil
        setCarets(pending.carets)
    }

    private func setCarets(_ values: [EditorCaret]) {
        let source = string as NSString
        var normalized: [EditorCaret] = []
        for candidate in values {
            let snapped = snappedRange(candidate.range, in: source)
            var caret = EditorCaret(range: snapped, padding: candidate.padding, endPadding: candidate.endPadding)
            normalized.removeAll { $0 == caret }
            for i in normalized.indices.reversed() {
                let old = normalized[i]
                let crosses = caret.range.location < NSMaxRange(old.range) && old.range.location < NSMaxRange(caret.range)
                let sharedStart = caret.range.location == old.range.location && caret.padding == old.padding
                if crosses || sharedStart {
                    caret = EditorCaret(range: NSUnionRange(old.range, caret.range))
                    normalized.remove(at: i)
                }
            }
            normalized.append(caret)
        }
        guard let primary = normalized.last else { clearAdditionalCarets(); return }
        carets = normalized
        setSelectedRange(primary.range)
        needsDisplay = true
    }

    private func revealPrimaryCaret() {
        guard let primary = carets.last else { return }
        if primary.endPadding == 0 {
            scrollRangeToVisible(primary.range)
        } else {
            let point = insertionPosition(at: NSMaxRange(primary.range))
            scrollToVisible(NSRect(x: point.x + CGFloat(primary.endPadding) * spaceWidth,
                                   y: point.y, width: 2, height: point.height))
        }
    }

    private func beginCaretGesture(_ event: NSEvent, additive: Bool) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        caretGesture = CaretGesture(start: point, additive: additive)
    }

    private func moveCaretGesture(_ event: NSEvent) {
        guard var gesture = caretGesture else { return }
        let point = convert(event.locationInWindow, from: nil)
        if !gesture.dragging, abs(point.x - gesture.start.x) < 3, abs(point.y - gesture.start.y) < 3 { return }
        gesture.dragging = true
        caretGesture = gesture
        autoscroll(with: event)
        setCarets(rectangle(from: gesture.start, to: convert(event.locationInWindow, from: nil)))
    }

    private func endCaretGesture(_ event: NSEvent) {
        guard let gesture = caretGesture else { return }
        moveCaretGesture(event)
        if caretGesture?.dragging != true {
            let target = caret(at: gesture.start)
            let existing = carets.isEmpty ? [EditorCaret(range: selectedRange())] : carets
            setCarets(gesture.additive ? existing + [target] : [target])
        }
        caretGesture = nil
    }

    private var spaceWidth: CGFloat { sourceFont.pointSize / 2 }

    func gridColumn(at offset: Int) -> Int {
        let source = string as NSString
        let point = min(max(offset, 0), source.length)
        let caret = point < source.length ? source.rangeOfComposedCharacterSequence(at: point).location : point
        var first = 0
        source.getLineStart(&first, end: nil, contentsEnd: nil, for: NSRange(location: caret, length: 0))
        return SourceGridUnicode.column(in: source.substring(with: NSRange(location: first, length: caret - first)))
    }

    private func row(at vertical: CGFloat) -> EditorRow {
        guard let layoutManager, let textContainer else { return EditorRow(glyphs: .init(), frame: .zero) }
        let y = max(vertical - textContainerOrigin.y, 0)
        let glyph = layoutManager.glyphIndex(for: NSPoint(x: 0, y: y), in: textContainer)
        let extra = layoutManager.extraLineFragmentRect
        if layoutManager.extraLineFragmentTextContainer === textContainer, y >= extra.minY {
            return EditorRow(glyphs: .init(), frame: extra)
        }
        guard layoutManager.isValidGlyphIndex(glyph) else {
            return EditorRow(glyphs: .init(), frame: NSRect(x: 0, y: 0, width: textContainer.containerSize.width, height: 17))
        }
        var range = NSRange()
        let frame = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &range)
        return EditorRow(glyphs: range, frame: frame)
    }

    private func points(in row: EditorRow) -> [EditorInsertionPoint] {
        guard let layoutManager, row.glyphs.length > 0 else {
            return [EditorInsertionPoint(offset: (string as NSString).length, x: textContainer?.lineFragmentPadding ?? 0)]
        }
        let character = layoutManager.characterIndexForGlyph(at: row.glyphs.location)
        let count = layoutManager.getLineFragmentInsertionPoints(forCharacterAt: character, alternatePositions: false,
                                                                  inDisplayOrder: true, positions: nil, characterIndexes: nil)
        var indices = [Int](repeating: 0, count: count)
        var positions = [CGFloat](repeating: 0, count: count)
        _ = layoutManager.getLineFragmentInsertionPoints(forCharacterAt: character, alternatePositions: false,
                                                         inDisplayOrder: true, positions: &positions, characterIndexes: &indices)
        return zip(indices, positions).map { EditorInsertionPoint(offset: $0, x: row.frame.minX + $1) }
    }

    private func caret(at point: NSPoint) -> EditorCaret {
        caret(atX: point.x, in: row(at: point.y))
    }

    private func caret(atX x: CGFloat, in row: EditorRow) -> EditorCaret {
        let points = points(in: row)
        let location = x - textContainerOrigin.x
        guard let closest = points.min(by: { abs($0.x - location) < abs($1.x - location) }) else {
            return EditorCaret(range: .init(location: 0, length: 0))
        }
        let source = string as NSString
        let atLineEnd = closest.offset == source.length || [10, 13, 0x2028, 0x2029].contains(source.character(at: closest.offset))
        let extra = atLineEnd ? Int(min(20_000, max(0, ((location - closest.x) / max(1, spaceWidth)).rounded()))) : 0
        return EditorCaret(range: NSRange(location: closest.offset, length: 0), padding: extra, endPadding: extra)
    }

    private func rectangle(from a: NSPoint, to b: NSPoint) -> [EditorCaret] {
        guard let layoutManager else { return [] }
        let first = row(at: min(a.y, b.y))
        let last = row(at: max(a.y, b.y))
        let left = min(a.x, b.x)
        let right = max(a.x, b.x)
        var result: [EditorCaret] = []
        func appendRow(_ row: EditorRow) {
            let start = caret(atX: left, in: row)
            let end = caret(atX: right, in: row)
            result.append(EditorCaret(range: NSUnionRange(start.range, end.range), padding: start.padding,
                                      endPadding: max(start.padding, end.padding)))
        }
        if first.glyphs.length > 0 {
            let end = last.glyphs.length > 0 ? NSMaxRange(last.glyphs) : layoutManager.numberOfGlyphs
            let glyphs = NSRange(location: first.glyphs.location, length: end - first.glyphs.location)
            layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, range, _ in appendRow(EditorRow(glyphs: range, frame: rect)) }
        }
        if last.glyphs.length == 0 { appendRow(last) }
        if b.y < a.y { result.reverse() }
        return result
    }

    private func insertionPosition(at offset: Int) -> (x: CGFloat, y: CGFloat, height: CGFloat) {
        guard let layoutManager, let textContainer else { return (0, 0, 17) }
        let origin = textContainerOrigin
        let source = string as NSString
        guard source.length > 0 else { return (origin.x + textContainer.lineFragmentPadding, origin.y, 17) }
        let glyph = layoutManager.glyphIndexForCharacter(at: min(offset, max(0, source.length - 1)))
        let row: EditorRow
        if offset == source.length, layoutManager.extraLineFragmentTextContainer === textContainer {
            row = EditorRow(glyphs: .init(), frame: layoutManager.extraLineFragmentRect)
        } else if layoutManager.isValidGlyphIndex(glyph) {
            var glyphs = NSRange()
            let frame = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &glyphs)
            row = EditorRow(glyphs: glyphs, frame: frame)
        } else {
            row = EditorRow(glyphs: .init(), frame: NSRect(x: 0, y: 0, width: 0, height: 17))
        }
        let points = points(in: row)
        let insertion = points.min(by: { abs($0.offset - offset) < abs($1.offset - offset) })
        return (origin.x + (insertion?.x ?? 0), origin.y + row.frame.minY, max(1, row.frame.height))
    }
}

private struct EditorCaret: Equatable {
    var range: NSRange
    var padding = 0
    var endPadding = 0
    var isEmpty: Bool { range.length == 0 && padding == endPadding }
}

private struct CaretGesture {
    let start: NSPoint
    let additive: Bool
    var dragging = false
}

private struct CaretComposition {
    let carets: [EditorCaret]
    let primaryText: String
}

private struct EditorRow {
    let glyphs: NSRange
    let frame: NSRect
}

private struct EditorInsertionPoint {
    let offset: Int
    let x: CGFloat
}

private enum CaretCommand {
    case insert(String, pair: Bool), backward, forward, newline, tab, outdent
}

private struct CaretEdit {
    let index: Int
    let range: NSRange
    let text: String
    let pad: Int
    let newSelection: NSRange
    let newPadding: Int
}

private extension EditorTextView {
    func snappedRange(_ range: NSRange, in source: NSString) -> NSRange {
        let start = min(range.location, source.length)
        if range.length > 0 {
            let end = min(NSMaxRange(range), source.length)
            if end > start {
                return NSUnionRange(source.editorCharacter(at: start), source.editorCharacter(at: end - 1))
            }
        }
        if start == source.length { return NSRange(location: start, length: 0) }
        let grapheme = source.editorCharacter(at: start)
        return NSRange(location: grapheme.location, length: 0)
    }

    func copyCaretRanges() -> [EditorCaret]? {
        let source = string as NSString
        let wholeLines = carets.allSatisfy(\.isEmpty)
        var ranges = carets.sorted { $0.range.location < $1.range.location }
        if wholeLines {
            var seen = Set<NSRange>()
            ranges = ranges.compactMap { caret in
                let line = source.lineRange(for: caret.range)
                return seen.insert(line).inserted ? EditorCaret(range: line) : nil
            }
        }
        let copied = ranges.map { source.substring(with: $0.range) }.joined(separator: wholeLines ? "" : "\n")
        guard !copied.isEmpty else { return nil }
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(copied, forType: .string) ? ranges : nil
    }

    func moveAdditionalCarets(for keyCode: UInt16) -> Bool {
        guard [115, 119, 123, 124, 125, 126].contains(keyCode) else { return false }
        let source = string as NSString
        let moved = carets.map { caret -> EditorCaret in
            let start = caret.range.location
            let end = NSMaxRange(caret.range)
            let padding = caret.endPadding
            var offset = end
            var virtual = 0
            switch keyCode {
            case 123:
                if !caret.isEmpty { offset = start; virtual = caret.padding }
                else if padding > 0 { virtual = padding - 1 }
                else if start > 0 { offset = source.editorCharacter(at: start - 1).location }
            case 124:
                if !caret.isEmpty { virtual = padding }
                else if padding > 0 { virtual = padding + 1 }
                else if end < source.length { offset = NSMaxRange(source.editorCharacter(at: end)) }
            case 115, 119:
                var first = 0
                var last = 0
                source.getLineStart(&first, end: nil, contentsEnd: &last, for: NSRange(location: end, length: 0))
                offset = keyCode == 115 ? first : last
            default:
                let point = insertionPosition(at: end)
                let height = point.height
                let delta = keyCode == 126 ? -0.5 * height : 1.5 * height
                return self.caret(at: NSPoint(x: point.x + CGFloat(padding) * spaceWidth, y: point.y + delta))
            }
            return EditorCaret(range: NSRange(location: offset, length: 0), padding: virtual, endPadding: virtual)
        }
        setCarets(moved)
        revealPrimaryCaret()
        return true
    }

    func editAdditionalCarets(_ command: CaretCommand) {
        guard isEditable, hasAdditionalCarets else { return }
        let source = string as NSString
        let edits = carets.enumerated().map { planEdit(command, caret: $0.element, index: $0.offset, source: source) }
            .sorted { left, right in
                if left.range.location != right.range.location { return left.range.location < right.range.location }
                if left.range.length != right.range.length { return left.range.length > right.range.length }
                return left.pad < right.pad
            }
        guard let first = edits.first, let end = edits.map({ NSMaxRange($0.range) }).max() else { return }
        let base = first.range.location
        let affected = NSRange(location: base, length: end - base)
        let replacement = NSMutableString(capacity: affected.length)
        var cursor = base
        var lastPosition: Int?
        var existingPadding = 0
        var results = [EditorCaret](repeating: EditorCaret(range: .init()), count: edits.count)
        for edit in edits {
            let position = edit.range.location
            if position > cursor {
                replacement.append(source.substring(with: NSRange(location: cursor, length: position - cursor)))
                cursor = position
            }
            if position != lastPosition { existingPadding = 0; lastPosition = position }
            // Two paired or adjacent deletions may cover the same source character.
            // Each UTF-16 span is consumed once while the edit is assembled.
            if position < cursor, !edit.text.isEmpty { return }
            if !edit.text.isEmpty, edit.pad > existingPadding {
                replacement.append(String(repeating: " ", count: edit.pad - existingPadding))
                existingPadding = edit.pad
            }
            let selection = NSRange(location: base + replacement.length + edit.newSelection.location, length: edit.newSelection.length)
            results[edit.index] = EditorCaret(range: selection, padding: edit.newPadding, endPadding: edit.newPadding)
            replacement.append(edit.text)
            cursor = max(cursor, NSMaxRange(edit.range))
        }
        let updated = replacement as String
        let changed = source.substring(with: affected) != updated
        applyingCaretEdit = true
        defer { applyingCaretEdit = false }
        if changed {
            breakUndoCoalescing()
            guard shouldChangeText(in: affected, replacementString: updated) else { return }
            textStorage?.replaceCharacters(in: affected, with: updated)
        }
        setCarets(results)
        revealPrimaryCaret()
        if changed {
            didChangeText()
            breakUndoCoalescing()
        }
    }

    func planEdit(_ command: CaretCommand, caret: EditorCaret, index: Int, source: NSString) -> CaretEdit {
        let start = caret.range.location
        let padding = caret.padding
        let blank = NSRange(location: start, length: 0)
        func plan(_ range: NSRange, _ text: String = "", location: Int = 0, selection: Int = 0, virtual: Int = 0) -> CaretEdit {
            CaretEdit(index: index, range: range, text: text, pad: text.isEmpty ? 0 : padding,
                      newSelection: NSRange(location: location, length: selection), newPadding: virtual)
        }
        var first = 0
        var last = 0
        var contentsEnd = 0
        source.getLineStart(&first, end: &last, contentsEnd: &contentsEnd, for: blank)
        let linePrefix = source.substring(with: NSRange(location: first, length: start - first))
        let indent = String(linePrefix.prefix(while: { $0 == " " || $0 == "\t" }))
        switch command {
        case .backward, .forward, .outdent:
            if !caret.isEmpty { return plan(caret.range, virtual: padding) }
            if padding > 0 {
                if case .forward = command { return plan(blank, virtual: padding) }
                return plan(blank, virtual: padding - 1)
            }
            switch command {
            case .backward:
                guard start > 0 else { return plan(blank) }
                if let pair = delimiterDeletion(source: source, at: start) { return plan(pair) }
                return plan(source.editorCharacter(at: start - 1))
            case .forward:
                return start < source.length ? plan(source.editorCharacter(at: start)) : plan(blank)
            default:
                let previous = linePrefix.suffix(2)
                let count = previous.last == "\t" ? 1 : previous.reversed().prefix(while: { $0 == " " }).count
                return plan(NSRange(location: start - count, length: count))
            }
        case .newline:
            let newline = contentsEnd < last ? source.substring(with: NSRange(location: contentsEnd, length: last - contentsEnd))
                : source.range(of: "\r\n").location == NSNotFound ? "\n" : "\r\n"
            let text = newline + indent
            return plan(caret.range, text, location: (text as NSString).length)
        case .tab:
            let count = SourceGridUnicode.tabWidth(after: SourceGridUnicode.column(in: linePrefix) + padding)
            return plan(caret.range, String(repeating: " ", count: count), location: count)
        case let .insert(value, pair):
            if pair, let edit = delimiterInsertion(value, source: source, selection: caret.range,
                                                   contextOffset: start, canSkip: caret.isEmpty && padding == 0) {
                return plan(caret.range, edit, location: 1, selection: caret.range.length)
            }
            return plan(caret.range, value, location: (value as NSString).length, virtual: value.isEmpty ? padding : 0)
        }
    }

    func delimiterInsertion(_ value: String, source: NSString, selection: NSRange,
                            contextOffset: Int, canSkip: Bool) -> String? {
        guard Self.sourceDelimiterKeys.contains(value) else { return nil }
        let line = source.lineRange(for: NSRange(location: contextOffset, length: 0))
        let prefix = source.substring(with: NSRange(location: line.location, length: contextOffset - line.location))
        guard !TeXCompletion.isComment(prefix), prefix.reversed().prefix(while: { $0 == "\\" }).count.isMultiple(of: 2) else { return nil }
        if value == "{" || value == "[" {
            return value + source.substring(with: selection) + (value == "{" ? "}" : "]")
        }
        let end = NSMaxRange(selection)
        guard canSkip, selection.length == 0, end < source.length,
              source.substring(with: NSRange(location: end, length: 1)) == value else { return nil }
        return ""
    }

    func delimiterDeletion(source: NSString, at offset: Int) -> NSRange? {
        guard offset > 0, offset < source.length else { return nil }
        let pair = (source.character(at: offset - 1), source.character(at: offset))
        guard pair == (123, 125) || pair == (91, 93) else { return nil }
        return NSRange(location: offset - 1, length: 2)
    }
}

private extension NSString {
    func editorCharacter(at offset: Int) -> NSRange {
        let character = character(at: offset)
        if character == 10, offset > 0, self.character(at: offset - 1) == 13 {
            return NSRange(location: offset - 1, length: 2)
        }
        if character == 13, offset + 1 < length, self.character(at: offset + 1) == 10 {
            return NSRange(location: offset, length: 2)
        }
        return rangeOfComposedCharacterSequence(at: offset)
    }
}

private struct TeXCompletion {
    enum Kind { case command, label, citation }

    let kind: Kind
    let range: NSRange
    let prefix: String
    let seed: String
    let existingKeys: Set<String>

    init?(source: String, caret: Int) {
        let source = source as NSString
        let line = source.lineRange(for: NSRange(location: caret, length: 0))
        let leading = source.substring(with: NSRange(location: line.location, length: caret - line.location)) as NSString
        let all = NSRange(location: 0, length: leading.length)
        guard Self.comment.firstMatch(in: leading as String, range: all) == nil else { return nil }

        if let match = Self.reference.firstMatch(in: leading as String, range: all) {
            kind = leading.substring(with: match.range(at: 1)).lowercased().contains("cite") ? .citation : .label
            let typed = match.range(at: 3)
            prefix = leading.substring(with: typed)
            existingKeys = Set(leading.substring(with: match.range(at: 2)).split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
            let shift = typed.length == 0 ? 1 : 0
            seed = shift == 0 ? "" : leading.substring(with: NSRange(location: typed.location - 1, length: 1))
            range = NSRange(location: line.location + typed.location - shift, length: typed.length + shift)
        } else if let match = Self.command.firstMatch(in: leading as String, range: all) {
            kind = .command
            let typed = match.range(at: 1)
            prefix = leading.substring(with: typed)
            range = NSRange(location: line.location + typed.location, length: typed.length)
            seed = ""
            existingKeys = []
        } else {
            return nil
        }
    }

    private static let comment = try! NSRegularExpression(pattern: #"(?<!\\)(?:\\\\)*%"#)
    static func isComment(_ line: String) -> Bool {
        comment.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil
    }
    private static let command = try! NSRegularExpression(pattern: #"(?<!\\)(?:\\\\)*(\\[A-Za-z@]*)$"#)
    private static let reference = try! NSRegularExpression(pattern: #"(?<!\\)(?:\\\\)*\\([A-Za-z]*ref|[A-Za-z]*cite[A-Za-z]*)\*?(?:\[[^\]]*\]){0,2}\{((?:[^,{}]*,)*)[ \t]*([^,{}\s]*)$"#)

    static let commands = [
        "section", "subsection", "subsubsection", "chapter", "paragraph", "textbf", "textit", "emph", "texttt", "underline",
        "label", "ref", "eqref", "autoref", "pageref", "cref", "cite", "citep", "citet", "parencite", "textcite", "autocite",
        "nocite", "begin", "end", "itemize", "enumerate", "item", "equation", "align", "figure", "table",
        "frac", "sqrt", "sum", "int", "left", "right", "mathrm", "mathbf", "mathbb", "text",
        "alpha", "beta", "gamma", "delta", "epsilon", "theta", "lambda", "mu", "pi", "sigma", "phi", "omega", "infty", "times",
        "cdot", "leq", "geq", "neq", "rightarrow", "includegraphics", "caption", "centering", "input", "include", "usepackage",
        "documentclass", "newcommand", "bibliography", "bibliographystyle", "addbibresource", "printbibliography", "footnote",
        "url", "href", "title", "author", "date", "maketitle", "tableofcontents", "newpage",
    ].map { "\\" + $0 }

    static let snippets: [String: String] = {
        let singleArgument = [
            "section", "subsection", "subsubsection", "chapter", "paragraph", "textbf", "textit", "emph", "texttt", "underline",
            "label", "ref", "eqref", "autoref", "pageref", "cref", "cite", "citep", "citet", "parencite", "textcite", "autocite",
            "nocite", "end", "sqrt", "mathrm", "mathbf", "mathbb", "text", "caption", "input", "include", "usepackage", "documentclass",
            "bibliography", "bibliographystyle", "addbibresource", "footnote", "url", "title", "author", "date",
        ]
        var snippets = Dictionary(uniqueKeysWithValues: singleArgument.map { ("\\" + $0, "\\" + $0 + "{¦}") })
        snippets.merge([
            "\\begin": "\\begin{¦}\n  \n\\end{}",
            "\\itemize": "\\begin{itemize}\n  \\item ¦\n\\end{itemize}",
            "\\enumerate": "\\begin{enumerate}\n  \\item ¦\n\\end{enumerate}",
            "\\item": "\\item ¦",
            "\\equation": "\\begin{equation}\n  ¦\n\\end{equation}",
            "\\align": "\\begin{align}\n  ¦ &= \n\\end{align}",
            "\\figure": "\\begin{figure}[htbp]\n  \\centering\n  \\includegraphics[width=0.8\\linewidth]{¦}\n  \\caption{}\n  \\label{fig:}\n\\end{figure}",
            "\\table": "\\begin{table}[htbp]\n  \\centering\n  \\caption{¦}\n  \\begin{tabular}{ll}\n    \\hline\n     & \\\\\n    \\hline\n  \\end{tabular}\n  \\label{tab:}\n\\end{table}",
            "\\frac": "\\frac{¦}{}",
            "\\sum": "\\sum_{¦}^{}",
            "\\int": "\\int_{¦}^{}",
            "\\left": "\\left(¦\\right)",
            "\\includegraphics": "\\includegraphics[width=\\linewidth]{¦}",
            "\\newcommand": "\\newcommand{\\¦}{}",
            "\\href": "\\href{¦}{}",
        ], uniquingKeysWith: { _, snippet in snippet })
        return snippets
    }()
}

@MainActor
private final class SourceLineRuler: NSRulerView, TeXeedWindowContextMenu {
    private static let separatorWidth: CGFloat = 5
    weak var document: EditorDocument?
    var palette = EditorPalette(dark: false)
    private var measuredFont: NSFont?
    private var measuredDigits = 0

    func prepareWindowContextMenu(for event: NSEvent) {
        guard let editor = document?.textView, editor.hasSourceDocument else { return }
        editor.prepareWindowContextMenu(for: event)
    }

    func windowContextMenu(at point: NSPoint) -> NSMenu? {
        guard let editor = document?.textView, editor.hasSourceDocument else { return nil }
        return editor.windowContextMenu(at: point)
    }

    func updateWidth() {
        guard let document, !document.isPresentingMarkdown else { return }
        let font = document.textView.sourceFont
        let digits = max(2, String(document.lineStarts.count).count)
        guard font != measuredFont || digits != measuredDigits else { return }
        measuredFont = font
        measuredDigits = digits
        let widest = CTLineCreateWithAttributedString(NSAttributedString(
            string: String(repeating: "9", count: digits), attributes: [.font: font]))
        ruleThickness = SourceTypography.leftInset + CTLineGetTypographicBounds(widest, nil, nil, nil) + Self.separatorWidth
        needsDisplay = true
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let document, let scrollView,
              let layout = document.textView.layoutManager,
              let container = document.textView.textContainer,
              let context = NSGraphicsContext.current?.cgContext else { return }
        let view = document.textView
        let font = view.sourceFont
        let origin = view.textContainerOrigin
        let visible = scrollView.contentView.documentVisibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: palette.lineNumber]
        let labelEdge = ruleThickness - Self.separatorWidth
        (view.window?.firstResponder === view ? palette.question : palette.background).setFill()
        rect.intersection(bounds).fill()

        let separator = NSBezierPath()
        let separatorX = labelEdge + Self.separatorWidth / 2
        separator.move(to: NSPoint(x: separatorX, y: bounds.minY))
        separator.line(to: NSPoint(x: separatorX, y: bounds.maxY))
        separator.lineWidth = 1
        separator.lineCapStyle = .round
        separator.setLineDash([0, 2], count: 2, phase: 0)
        palette.lineNumber.setStroke()
        separator.stroke()

        func draw(line: Int, baseline: CGFloat) {
            let point = convert(NSPoint(x: 0, y: baseline + origin.y), from: view)
            let label = CTLineCreateWithAttributedString(NSAttributedString(string: "\(line + 1)", attributes: attributes))
            let width = CTLineGetTypographicBounds(label, nil, nil, nil)
            context.saveGState()
            context.translateBy(x: labelEdge - width, y: point.y)
            if isFlipped { context.scaleBy(x: 1, y: -1) }
            context.textMatrix = .identity
            context.textPosition = .zero
            CTLineDraw(label, context)
            context.restoreGState()
        }

        let visibleGlyphs = layout.glyphRange(forBoundingRect: visible, in: container)
        layout.enumerateLineFragments(forGlyphRange: visibleGlyphs) { fragment, _, _, glyphs, _ in
            guard glyphs.length > 0 else { return }
            let character = layout.characterIndexForGlyph(at: glyphs.location)
            let line = document.lineIndex(at: character)
            if document.lineStarts[line] == character {
                draw(line: line, baseline: fragment.minY + layout.location(forGlyphAt: glyphs.location).y)
            }
        }

        let lastLine = document.lineStarts.count - 1
        if document.lineStarts[lastLine] == (view.string as NSString).length {
            let fragment = layout.extraLineFragmentRect
            let defaultBaseline = layout.defaultBaselineOffset(for: font)
            if fragment.height > 0, visible.intersects(fragment) {
                // The empty fragment has no glyph. Keep the typesetter's space below the baseline.
                let belowBaseline = layout.defaultLineHeight(for: font) - defaultBaseline
                draw(line: lastLine, baseline: fragment.maxY - belowBaseline)
            } else if view.string.isEmpty {
                draw(line: 0, baseline: defaultBaseline)
            }
        }
    }
}

enum SourceLanguage {
    case tex, bibliography, markdown

    enum Kind { case command, comment, math, brace, number, field }

    struct Rule {
        let kind: Kind
        let expression: NSRegularExpression
        let capture: Int

        init(_ kind: Kind, _ pattern: String, capture: Int = 0) {
            self.kind = kind
            self.capture = capture
            expression = try! NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
        }
    }

    init(path: String) {
        switch URL(fileURLWithPath: path).pathExtension.lowercased() {
        case "bib": self = .bibliography
        case "md", "markdown": self = .markdown
        default: self = .tex
        }
    }

    var rules: [Rule] {
        switch self {
        case .tex: return Self.texRules
        case .bibliography: return Self.bibRules
        case .markdown: return Self.markdownRules
        }
    }

    private static let texRules: [Rule] = [
        Rule(.brace, #"[{}\[\]]"#),
        Rule(.number, #"\b\d+(?:\.\d+)?\b"#),
        Rule(.math, #"(?<!\\)\$\$?[^$\r\n]*\$\$?|\\\([^\r\n]*?\\\)|(?<!\\)\$\$?|\\[\[\]]"#),
        Rule(.command, #"\\(?:[A-Za-z@]+\*?|[^\s\[\]()])"#),
        Rule(.comment, #"(?<!\\)(?:\\\\)*(%[^\r\n]*)"#, capture: 1),
    ]
    private static let bibRules: [Rule] = [
        Rule(.brace, #"[{}(),=]"#),
        Rule(.number, #"\b\d+(?:\.\d+)?\b"#),
        Rule(.field, #"\b[A-Za-z][A-Za-z0-9_.:-]*(?=\s*=)"#),
        Rule(.command, #"@[A-Za-z]+"#),
        Rule(.comment, #"(?<!\\)%[^\r\n]*"#),
    ]
    private static let markdownRules: [Rule] = [
        Rule(.command, #"^\s{0,3}#{1,6}\s[^\r\n]*|^\s*(?:[-+*]|\d+[.)])(?=\s)"#),
        Rule(.field, #"\[[^\r\n\]]*\]\([^\r\n)]*\)"#),
        Rule(.math, #"(?<!\\)\$\$?[^$\r\n]*\$\$?"#),
        Rule(.number, #"`+[^`\r\n]*`+"#),
    ]
}

struct EditorPalette {
    let dark: Bool
    var background: NSColor { color(dark ? 0x2C2525 : 0xFFFFFF) }
    var foreground: NSColor { color(dark ? 0xD8CCC8 : 0x1F2328) }
    var question: NSColor { color(dark ? 0x332C2C : 0xF0F2F5) }
    var lineNumber: NSColor { color(dark ? 0x72696A : 0x8C959F) }
    var currentLine: NSColor { color(dark ? 0x383030 : 0xF6F8FA) }
    var selection: NSColor { color(dark ? 0xA8C7FA : 0x0969DA) }
    var selectionInk: NSColor { color(dark ? 0x17243A : 0xFFFFFF) }

    func color(for kind: SourceLanguage.Kind) -> NSColor {
        switch kind {
        case .command: color(dark ? 0xFD6883 : 0xCF222E)
        case .comment: color(dark ? 0x938889 : 0x6E7781)
        case .math: color(dark ? 0xF9CC6C : 0x0A3069)
        case .brace: color(dark ? 0xC3B7B8 : 0x1F2328)
        case .number: color(dark ? 0xA8A9EB : 0x0550AE)
        case .field: color(dark ? 0x85DACC : 0x953800)
        }
    }

    private func color(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
                green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
}

private extension SourceSearchMatch {
    var range: NSRange { NSRange(location: offset, length: length) }
}
