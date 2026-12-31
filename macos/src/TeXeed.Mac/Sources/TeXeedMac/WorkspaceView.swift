import AppKit
import WebKit

struct Palette {
    let dark: Bool

    var sidebar: NSColor { color(0x211c1c, 0xf6f8fa) }
    var panel: NSColor { color(0x403838, 0xeaeef2) }
    var editor: NSColor { color(0x2c2525, 0xffffff) }
    var preview: NSColor { color(0x191515, 0xeaeef2) }
    var ink: NSColor { color(0xfff1f3, 0x24292f) }
    var muted: NSColor { color(0xc3b7b8, 0x57606a) }
    var accent: NSColor { color(0xf9cc6c, 0x0969da) }
    var thinking: NSColor { color(0x80c693, 0x1a7f37) }
    var chatInk: NSColor { color(0xfff1f3, 0x1f2328) }
    var chatMuted: NSColor { color(0xc3b7b8, 0x656d76) }
    var chatFocus: NSColor { color(0xc9798c, 0x0969da) }
    var chatHeading: NSColor { color(0xd8c09b, 0x8b6428) }
    var chatDivider: NSColor { color(0x443a36, 0x8c959f) }
    var revisionCaret: NSColor { color(0x48e4c2, 0x00846f) }
    var line: NSColor { color(0x403838, 0xd0d7de) }
    var composerChoiceHover: NSColor { color(0x4b4242, 0xddf4ff) }
    var practiceInk: NSColor { chatInk }
    var practiceFieldFocus: NSColor { color(0x569de5, 0x569de5) }
    var practiceChoiceBorder: NSColor { color(0x938889, 0x8c959f) }
    var practiceSelection: NSColor { color(0xa8c7fa, 0x0969da) }
    var practiceSelectionInk: NSColor { color(0x17243a, 0xffffff) }
    var practiceMuted: NSColor { chatMuted }
    var guide: NSColor { color(0x5b5353, 0xd8dee4) }
    var practiceGuide: NSColor { guide }
    var practiceGrade: NSColor { color(0xd8c09b, 0x8b6428) }

    private func color(_ darkValue: UInt32, _ lightValue: UInt32) -> NSColor {
        let value = dark ? darkValue : lightValue
        return NSColor(
            srgbRed: Double((value >> 16) & 255) / 255,
            green: Double((value >> 8) & 255) / 255,
            blue: Double(value & 255) / 255,
            alpha: 1
        )
    }
}

@MainActor class ActionButton: NSButton {
    var fire: (() -> Void)?
    var handlesKeyboardActivation: Bool { false }
    private var spacePressed = false

    convenience init(_ title: String, symbol: String? = nil, fire: @escaping () -> Void) {
        self.init(frame: .zero)
        if let symbol, let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: title) {
            image = icon
            imagePosition = .imageOnly
            setAccessibilityLabel(title)
        } else {
            self.title = title
        }
        toolTip = title
        isBordered = false
        bezelStyle = .inline
        focusRingType = .default
        target = self
        action = #selector(invoke)
        self.fire = fire
    }

    @objc private func invoke() { fire?() }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift, .function])
        guard handlesKeyboardActivation, isEnabled, flags.isEmpty else { super.keyDown(with: event); return }
        switch event.keyCode {
        case 36, 76:
            if !event.isARepeat { invoke() }
        case 49:
            if !spacePressed { spacePressed = true; highlight(true) }
        default:
            super.keyDown(with: event)
        }
    }

    override func keyUp(with event: NSEvent) {
        guard event.keyCode == 49, spacePressed else { super.keyUp(with: event); return }
        spacePressed = false
        highlight(false)
        if isEnabled { invoke() }
    }

    func cancelSpacePress() {
        if spacePressed { spacePressed = false; highlight(false) }
    }

    override func resignFirstResponder() -> Bool {
        cancelSpacePress()
        return super.resignFirstResponder()
    }

    func setAnnotationNumber(_ number: Int, palette: Palette) {
        let label = String(number)
        let color = palette.accent.cgColor
        guard title != label || layer?.backgroundColor != color else { return }
        attributedTitle = NSAttributedString(string: label, attributes: [
            .font: NSFont.systemFont(ofSize: 12), .foregroundColor: palette.dark ? palette.editor : NSColor.white
        ])
        layer?.backgroundColor = color
        setAccessibilityLabel("编辑批注 \(label)")
        toolTip = "编辑批注 \(label)"
    }
}

@MainActor private final class WorkspaceSplitView: NSView {
    static let minimumPaneWidth: CGFloat = 240
    private static let initialLeftFraction: CGFloat = 1 / 1.95

    let grip = WorkspaceDivider()
    private let left: NSView
    private let right: NSView
    private(set) var leftFraction = initialLeftFraction

    init(left: NSView, right: NSView) {
        self.left = left
        self.right = right
        super.init(frame: .zero)
        setAccessibilityIdentifier("TeXeed.BaseSplit")
        grip.isHidden = true
        grip.setAccessibilityIdentifier("TeXeed.PreviewDivider")
        grip.currentPosition = { [weak left] in left?.frame.maxX ?? 0 }
        addSubview(left)
        addSubview(right)
        addSubview(grip)
    }

    required init?(coder: NSCoder) { nil }

    var minimumWidth: CGFloat {
        left.isHidden || right.isHidden ? Self.minimumPaneWidth : 2 * Self.minimumPaneWidth + WorkspaceDivider.lineWidth
    }

    var persistentLeftFraction: Double {
        let total = left.frame.width + right.frame.width
        return grip.isHidden || total <= 0 ? leftFraction : left.frame.width / total
    }

    func restoreLeftFraction(_ saved: Double?) {
        leftFraction = saved.flatMap { $0 > 0 && $0 < 1 ? $0 : nil } ?? Self.initialLeftFraction
        arrangePanes()
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) { arrangePanes() }

    func arrangePanes() {
        let isSinglePane = left.isHidden || right.isHidden
        if grip.isHidden != isSinglePane { grip.isHidden = isSinglePane }
        if isSinglePane {
            let visible = left.isHidden ? right : left
            if visible.frame != bounds { visible.frame = bounds }
            return
        }
        let width = max(0, bounds.width - WorkspaceDivider.lineWidth)
        let leftWidth = boundedLeftWidth(width * leftFraction, in: width)
        let leftFrame = NSRect(x: bounds.minX, y: bounds.minY, width: leftWidth, height: bounds.height)
        let rightFrame = NSRect(x: leftFrame.maxX + WorkspaceDivider.lineWidth, y: bounds.minY,
                                width: width - leftWidth, height: bounds.height)
        if left.frame != leftFrame { left.frame = leftFrame }
        if right.frame != rightFrame { right.frame = rightFrame }
        let gripFrame = NSRect(x: leftFrame.maxX - WorkspaceDivider.overlap, y: bounds.minY,
                               width: WorkspaceDivider.hitWidth, height: bounds.height)
        if grip.frame != gripFrame { grip.frame = gripFrame }
    }

    func setPosition(_ position: CGFloat) {
        guard !grip.isHidden else { return }
        let width = max(0, bounds.width - WorkspaceDivider.lineWidth)
        guard width > 0 else { return }
        let leftWidth = boundedLeftWidth(position - bounds.minX, in: width)
        guard abs(leftWidth - left.frame.width) > 0.0001 else { return }
        leftFraction = leftWidth / width
        arrangePanes()
    }

    private func boundedLeftWidth(_ width: CGFloat, in available: CGFloat) -> CGFloat {
        let minimum = min(Self.minimumPaneWidth, available / 2)
        return min(max(width, minimum), available - minimum)
    }
}

@MainActor private final class ProjectFileContextMenu: NSMenu {
    let path: String

    init(path: String) {
        self.path = path
        super.init(title: "")
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

@MainActor private final class SidebarRail: NSView {
    var onDoubleClick: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onDoubleClick?() }
        else { super.mouseDown(with: event) }
    }
}

@MainActor private final class WorkspaceDivider: NSView, TeXeedWorkspaceResizeCapture {
    static let lineWidth: CGFloat = 2
    static let overlap: CGFloat = 3
    static let hitWidth = lineWidth + 2 * overlap

    var line = NSColor.separatorColor
    var accent = NSColor.controlAccentColor
    var currentPosition: (() -> CGFloat)?
    var onMove: ((CGFloat) -> Void)?
    var undoOnPress: (() -> (() -> Void))?
    private var press: (pointer: CGFloat, position: CGFloat, undo: (() -> Void)?)?
    private var track: NSTrackingArea?
    private var hovered = false
    private var dragging = false

    var capturesWorkspaceResize: Bool { press != nil }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let superview else { return nil }
        let local = convert(point, from: superview)
        return local.x >= bounds.minX && local.x <= bounds.maxX &&
            local.y >= bounds.minY && local.y < bounds.maxY ? self : nil
    }

    override func draw(_ dirtyRect: NSRect) {
        line.setFill()
        bounds.insetBy(dx: Self.overlap, dy: 0).fill()
        if hovered || dragging {
            accent.withAlphaComponent(dragging ? 0.55 : 0.30).setFill()
            bounds.fill()
        }
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard track == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        track = area
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if window !== newWindow {
            cancelDrag()
            let center = NotificationCenter.default
            if let window { center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window) }
            if let newWindow {
                center.addObserver(self, selector: #selector(windowResignedKey(_:)), name: NSWindow.didResignKeyNotification,
                                   object: newWindow)
            }
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidHide() {
        super.viewDidHide()
        cancelDrag()
        setHovered(false)
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }

    override func mouseExited(with event: NSEvent) { setHovered(false) }

    @objc private func windowResignedKey(_ notification: Notification) {
        cancelDrag()
        setHovered(false)
    }

    private func setHovered(_ value: Bool) {
        guard hovered != value else { return }
        hovered = value
        needsDisplay = true
    }

    override func resignFirstResponder() -> Bool {
        cancelDrag()
        return super.resignFirstResponder()
    }

    override func mouseDown(with event: NSEvent) {
        guard let position = currentPosition?() else { return }
        window?.makeFirstResponder(self)
        press = (event.locationInWindow.x, position, undoOnPress?())
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press else { return }
        let delta = event.locationInWindow.x - press.pointer
        if !dragging, delta != 0 {
            dragging = true
            needsDisplay = true
        }
        guard dragging, let position = currentPosition?() else { return }
        // WPF's splitter snaps each movement relative to the current line to a full DIP.
        let movement = (press.position + delta - position).rounded(.toNearestOrEven)
        if movement != 0 { onMove?(position + movement) }
    }

    override func mouseUp(with event: NSEvent) {
        press = nil
        setHovered(bounds.contains(convert(event.locationInWindow, from: nil)))
        if dragging {
            dragging = false
            needsDisplay = true
        }
    }

    private func cancelDrag() {
        let undo = press?.undo
        press = nil
        if dragging {
            dragging = false
            needsDisplay = true
            undo?()
        }
    }

    override func keyDown(with event: NSEvent) {
        if press != nil {
            if event.keyCode == 53 { cancelDrag() }
            return
        }
        guard let position = currentPosition?() else { return }
        switch event.keyCode {
        case 123: onMove?(position - 10)
        case 124: onMove?(position + 10)
        case 125, 126: break
        default: super.keyDown(with: event)
        }
    }
}

@MainActor private final class SidebarListScroll: NSScrollView {
    override func tile() {
        super.tile()
        guard let table = documentView as? NSTableView, let column = table.tableColumns.first,
              contentSize.width > 24 else { return }
        let width = contentSize.width
        if abs(table.frame.width - width) > 0.5 {
            table.setFrameSize(NSSize(width: width, height: table.frame.height))
        }
        if abs(column.width - width) > 0.5 { column.width = width }
    }
}

@MainActor private final class SidebarTable: NSTableView {
    var revealsClippedTitles = true
    var handleTreeKey: ((NSEvent) -> Bool)?
    var onKeyboardSelection: ((Int) -> Void)?
    var projectFileMenu: ((Int) -> NSMenu?)? {
        didSet { updateProjectContextMonitor() }
    }
    private weak var revealedCell: SidebarCell?
    private var releaseMonitor: Any?
    private var projectContextMonitor: Any?
    private var projectContextPress: (type: NSEvent.EventType, point: NSPoint, menu: NSMenu?)?

    override func rightMouseDown(with event: NSEvent) {
        if revealsClippedTitles { revealTitle(with: event, until: .rightMouseUp) }
        else { super.rightMouseDown(with: event) }
    }

    override func mouseDown(with event: NSEvent) {
        if revealsClippedTitles && event.modifierFlags.contains(.control) {
            revealTitle(with: event, until: .leftMouseUp)
        } else { super.mouseDown(with: event) }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 109, !event.isARepeat,
           event.modifierFlags.intersection([.control, .shift, .command, .option]) == .shift,
           window?.firstResponder === self, let projectFileMenu, selectedRow >= 0 {
            let row = rect(ofRow: selectedRow).intersection(visibleRect)
            if !row.isEmpty, let menu = projectFileMenu(selectedRow) {
                menu.popUp(positioning: nil, at: NSPoint(x: row.midX, y: row.midY), in: self)
                return
            }
        }
        if handleTreeKey?(event) == true { return }
        let previous = selectedRow
        super.keyDown(with: event)
        if selectedRow != previous { onKeyboardSelection?(selectedRow) }
    }

    override func rightMouseUp(with event: NSEvent) {
        stopRevealingTitle()
        super.rightMouseUp(with: event)
    }

    private func revealTitle(with event: NSEvent, until release: NSEvent.EventTypeMask) {
        stopRevealingTitle()
        let row = row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0, let cell = view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCell,
              cell.revealClippedTitle() else { return }
        revealedCell = cell
        releaseMonitor = NSEvent.addLocalMonitorForEvents(matching: release) { [weak self] event in
            self?.stopRevealingTitle()
            return event
        }
    }

    private func updateProjectContextMonitor() {
        guard window != nil, projectFileMenu != nil else {
            removeProjectContextMonitor()
            return
        }
        guard projectContextMonitor == nil else { return }
        projectContextMonitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .rightMouseUp, .leftMouseDown,
                                                                           .leftMouseUp, .leftMouseDragged]) { [weak self] event in
            self?.handleProjectContext(event) == true ? nil : event
        }
    }

    private func removeProjectContextMonitor() {
        if let projectContextMonitor { NSEvent.removeMonitor(projectContextMonitor) }
        projectContextMonitor = nil
        projectContextPress = nil
    }

    private func handleProjectContext(_ event: NSEvent) -> Bool {
        guard let window, event.window === window, !isHiddenOrHasHiddenAncestor else { return false }
        switch event.type {
        case .rightMouseDown, .leftMouseDown:
            projectContextPress = nil
            guard event.type == .rightMouseDown || event.modifierFlags.contains(.control),
                  let content = window.contentView, let projectFileMenu else { return false }
            let point = convert(event.locationInWindow, from: nil)
            let hitPoint = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
            guard visibleRect.contains(point), let hit = content.hitTest(hitPoint),
                  hit === self || hit.isDescendant(of: self) else { return false }
            projectContextPress = (event.type, point, projectFileMenu(row(at: point)))
            return true
        case .leftMouseDragged:
            return projectContextPress?.type == .leftMouseDown
        case .rightMouseUp, .leftMouseUp:
            let downType: NSEvent.EventType = event.type == .rightMouseUp ? .rightMouseDown : .leftMouseDown
            guard let press = projectContextPress, press.type == downType else { return false }
            projectContextPress = nil
            press.menu?.popUp(positioning: nil, at: press.point, in: self)
            return true
        default:
            return false
        }
    }

    func stopRevealingTitle() {
        revealedCell?.restoreClippedTitle()
        revealedCell = nil
        if let releaseMonitor { NSEvent.removeMonitor(releaseMonitor) }
        releaseMonitor = nil
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window {
            stopRevealingTitle()
            removeProjectContextMonitor()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateProjectContextMonitor()
    }
}

@MainActor private final class SidebarCell: NSTableCellView {
    private let indent: CGFloat
    private let title: NSTextField
    private let note: NSTextField?
    private let icon: NSImageView?
    private let isSearchResult: Bool
    private var titleViewport: NSView?

    init(row: SidebarRow, color: NSColor, isSearchResult: Bool = false) {
        self.isSearchResult = isSearchResult
        indent = CGFloat(row.indent * 11 + 4)
        title = NSTextField(labelWithString: row.title)
        note = row.subtitle.map(NSTextField.init(labelWithString:))
        let symbol = row.group == nil ? row.symbol : row.expanded ? "chevron.down" : "chevron.right"
        icon = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }.map(NSImageView.init(image:))
        super.init(frame: .zero)
        toolTip = row.tooltip ?? row.title
        title.font = .systemFont(ofSize: 13, weight: row.group == nil ? .regular : .semibold)
        title.lineBreakMode = .byTruncatingTail
        title.textColor = color
        addSubview(title)
        if let note {
            note.font = .systemFont(ofSize: isSearchResult ? 11 : 10)
            note.lineBreakMode = .byTruncatingTail
            note.textColor = color.withAlphaComponent(0.8)
            addSubview(note)
        }
        if let icon {
            icon.contentTintColor = color
            addSubview(icon)
        }
    }

    required init?(coder: NSCoder) { nil }

    func revealClippedTitle() -> Bool {
        let fullWidth = ceil(title.intrinsicContentSize.width)
        let distance = fullWidth - title.frame.width
        guard distance > 0.5 else { return false }

        let viewport = NSView(frame: title.frame)
        viewport.clipsToBounds = true
        addSubview(viewport)
        title.removeFromSuperview()
        viewport.addSubview(title)
        titleViewport = viewport
        toolTip = nil
        title.frame = NSRect(x: 0, y: 0, width: fullWidth, height: viewport.bounds.height)
        title.lineBreakMode = .byClipping
        title.wantsLayer = true

        let travel = Double(distance) / 45
        let pause = 0.6
        let duration = (travel + pause) * 2
        let shift = CAKeyframeAnimation(keyPath: "transform.translation.x")
        shift.values = [0, -distance, -distance, 0, 0]
        shift.keyTimes = [0, travel / duration, (travel + pause) / duration, (travel * 2 + pause) / duration, 1]
            .map(NSNumber.init(value:))
        shift.beginTime = CACurrentMediaTime() + 0.4
        shift.duration = duration
        shift.repeatCount = .infinity
        title.layer?.add(shift, forKey: "revealOutlineTitle")
        return true
    }

    func restoreClippedTitle() {
        guard let viewport = titleViewport else { return }
        title.layer?.removeAnimation(forKey: "revealOutlineTitle")
        title.wantsLayer = false
        title.removeFromSuperview()
        title.frame = viewport.frame
        addSubview(title)
        title.lineBreakMode = .byTruncatingTail
        toolTip = title.stringValue
        viewport.removeFromSuperview()
        titleViewport = nil
    }

    override func layout() {
        super.layout()
        if isSearchResult {
            let width = max(0, bounds.width - 20)
            title.frame = NSRect(x: 10, y: bounds.height - 25.29, width: width, height: 17.29)
            note?.frame = NSRect(x: 10, y: title.frame.minY - 18.63, width: width, height: 14.63)
            return
        }
        let left = indent + (icon == nil ? 0 : 18)
        let width = max(0, bounds.width - left - 3)
        let titleHeight = ceil(title.intrinsicContentSize.height)
        let noteHeight = note.map { ceil($0.intrinsicContentSize.height) } ?? 0
        let bottom = floor((bounds.height - titleHeight - noteHeight) / 2)
        let labelFrame = NSRect(x: left, y: bottom + noteHeight, width: width, height: titleHeight)
        if let titleViewport {
            if abs(labelFrame.width - titleViewport.frame.width) > 0.5 {
                restoreClippedTitle()
                title.frame = labelFrame
            } else { titleViewport.frame = labelFrame }
        } else { title.frame = labelFrame }
        note?.frame = NSRect(x: left, y: bottom, width: width, height: noteHeight)
        icon?.frame = NSRect(x: indent, y: floor((bounds.height - 13) / 2), width: 13, height: 13)
    }
}

struct SidebarRow: Equatable {
    let title: String
    var subtitle: String? = nil
    var path: String? = nil
    var line: Int? = nil
    var indent: Int = 0
    var group: String? = nil
    var expanded = true
    var symbol: String? = nil
    var tooltip: String? = nil
}

enum SidebarMode: Int, CaseIterable {
    case outline, files, search, bookmarks, labels, todos

    var title: String {
        switch self {
        case .outline: return "文档大纲"
        case .files: return "项目文件"
        case .search: return "全文搜索"
        case .bookmarks: return "书签"
        case .labels: return "标签与引用"
        case .todos: return "待办"
        }
    }

    var glyph: String {
        switch self {
        case .outline: return "list.bullet.indent"
        case .files: return "folder"
        case .search: return "magnifyingglass"
        case .bookmarks: return "bookmark"
        case .labels: return "tag"
        case .todos: return "checklist"
        }
    }

    var key: String {
        switch self {
        case .outline: return "outline"
        case .files: return "files"
        case .search: return "search"
        case .bookmarks: return "bookmarks"
        case .labels: return "labels"
        case .todos: return "todos"
        }
    }

    var filterable: Bool { self == .files || self == .search || self == .bookmarks || self == .labels }
    var usesProjectSearchField: Bool { self == .search || self == .labels }
}

enum WorkspaceTabLocation: Hashable {
    case base(WorkspaceTabGroup)
    case dock(String)
}

@MainActor final class WorkspaceView: NSView, NSTableViewDelegate, NSTableViewDataSource, NSSearchFieldDelegate, WKNavigationDelegate {
    private let leftEditor = SourceEditor(frame: .zero)
    private let rightEditor = SourceEditor(frame: .zero)
    private let leftPreview = PDFPreview(frame: .zero)
    private var lastSourceGroup: WorkspaceTabGroup = .left
    private var lastSourceDockID: String?
    private var dockEditors: [String: SourceEditor] = [:]
    private var sourceFontPreferences = SourceFontPreferences.defaults
    var onDockSourceEditor: ((SourceEditor) -> Void)?
    var editor: SourceEditor { lastSourceDockID.flatMap { dockEditors[$0] } ?? sourceEditor(in: lastSourceGroup) }
    var sourceEditors: [SourceEditor] { [leftEditor, rightEditor] + Array(dockEditors.values) }
    let preview = PDFPreview(frame: .zero)
    let aiPane = AIWorkspaceView(frame: .zero)
    let additionalDocks = AdditionalPDFDocks(frame: NSRect(x: 0, y: 0, width: 380, height: 570))
    private let baseWorkspace = NSView()
    private let primaryPreviewPane = NSView(frame: NSRect(x: 0, y: 0, width: 477, height: 767))
    let search = NSTextField()
    private let listFilter = NSSearchField()
    private(set) var mode = SidebarMode.outline
    private var palette = Palette(dark: true)
    private var rows: [SidebarRow] = []
    private var outlineMouseClick: SidebarRow?
    private var localFilter: [SidebarMode: String] = [:]
    private lazy var split = WorkspaceSplitView(left: editorPane, right: previewPane)
    private static let railWidth: CGFloat = 42
    private static let railButtonHeight: CGFloat = 32
    private static let railInset: CGFloat = 3
    private static let sidebarMinimum: CGFloat = 242
    private let railHost = SidebarRail()
    private let sidebarDivider = WorkspaceDivider()
    private var sidebarWidthConstraint: NSLayoutConstraint!
    private let dockWorkspace = DockWorkspace()
    private var baseSplitMinimumWidth: NSLayoutConstraint!
    private let rail = NSStackView()
    private let sidebarPane = NSView(frame: NSRect(x: 42, y: 0, width: 252, height: 767))
    private let sidebarLayout = NSStackView()
    private let sidebarHeading = NSStackView()
    private var sidebarHeadingWidth: NSLayoutConstraint!
    private var projectSearchHeadingHeight: NSLayoutConstraint!
    private var sidebarListWidth: NSLayoutConstraint!
    private var sidebarListTop: NSLayoutConstraint!
    private let sidebarTreeActions = NSStackView()
    private let sidebarTitle = NSTextField(labelWithString: "文档大纲")
    private let priorityZone = PriorityDropZone(frame: NSRect(x: 0, y: 0, width: 245, height: 55))
    private let priorityList = NSStackView()
    private let priorityHeading = NSTextField(labelWithString: "优先显示")
    private let priorityHint = NSTextField(wrappingLabelWithString: "将文件拖到这里，或右键设为优先显示")
    private let priorityScroll = NSScrollView()
    private var priorityHeight: NSLayoutConstraint?
    private var favorites: [String] = []
    private var fileHeading = "项目文件"
    private var sidebarOrder = SidebarMode.allCases
    private var railStartingOrder: [SidebarMode]?
    private var railPanSuppressClicks = false
    private let table = SidebarTable()
    private let emptyRows = NSTextField(wrappingLabelWithString: "")
    private let leftTabs = NSStackView()
    private let rightTabs = NSStackView()
    private let leftTabsScroll = WorkspaceTabStrip()
    private let rightTabsScroll = WorkspaceTabStrip()
    private let editorPane = NSView(frame: NSRect(x: 296, y: 0, width: 485, height: 767))
    private let previewPane = NSView(frame: NSRect(x: 783, y: 0, width: 477, height: 767))
    private let editorBody = NSView()
    private let previewBody = NSView()
    private let rightSourceBody = NSView()
    private let aiSettingsHost = NSView()
    private weak var previewFooter: NSView?
    private weak var sourceFooter: NSView?
    private weak var leftPreviewFooter: NSView?
    private weak var rightSourceFooter: NSView?
    private let noTab = NSTextField(labelWithString: "从左侧选择文件继续编辑")
    private let status = SourceStatusLabel("就绪")
    private let rightStatus = SourceStatusLabel("就绪")
    private let cursor = SourceStatusLabel("行 1，列 1  ·  LaTeX")
    private let outputButton = SourceOutputButton("⌃ 展开输出", fire: {})
    private let rightOutputButton = SourceOutputButton("⌃ 展开输出", fire: {})
    private let markdownButton = ActionButton("就地编辑", fire: {})
    private let rightMarkdownButton = ActionButton("就地编辑", fire: {})
    private let previewStatus = NSTextField(labelWithString: "等待首次编译")
    private let leftPreviewStatus = NSTextField(labelWithString: "等待首次编译")
    private let rightCursor = SourceStatusLabel("")
    private let outputHost = NSView()
    private let logs = NSTabView()
    private var outputExpanded = false
    private var outputAvailable = false
    private var logGroup: WorkspaceTabGroup = .left
    private var sourceStacks: [WorkspaceTabGroup: NSStackView] = [:]
    private var logMountConstraints: [NSLayoutConstraint] = []
    private var logHeight: NSLayoutConstraint?
    private var visibleSourceGroups: Set<WorkspaceTabGroup> = []
    static let baseTabHeight: CGFloat = 42
    private static let paneStatusHeight: CGFloat = 28
    private static let compileOutputHeight: CGFloat = 206
    private let logText = NSTextView()
    private let diagnosticStack = NSStackView(frame: NSRect(x: 0, y: 0, width: 390, height: 150))
    private var markdown: WKWebView?
    private var markdownTable: MarkdownTableEditor?
    private var bars: [NSView] = []
    private var railButtons: [ActionButton] = []
    private var sourceCatalog: [TabDefinition] = []
    private var previewCatalog: [TabDefinition] = []
    private var leftTabDefinitions: [TabDefinition] = []
    private var rightTabDefinitions: [TabDefinition] = []
    private var selectSourceTab: ((String) -> Void)?
    private var selectPreviewTab: ((String) -> Void)?
    private var closeSourceTab: ((String) -> Void)?
    private var closePreviewTab: ((String) -> Void)?
    private var showSourceTabPreview: ((String) -> Void)?
    private(set) var baseTabLayout = WorkspaceTabLayout()
    private(set) var primaryPreviewOrder: [String] = []
    private var editorPath: String?
    private var editorContent: String?
    private var showingMarkdown = false
    private var showsPreview = true
    private var isShowingAI = false
    private var isShowingAISettings = false
    private var showsSidebar = true
    private var expandedSidebarWidth: CGFloat = 294

    var onMode: ((SidebarMode) -> Void)?
    var onRow: ((SidebarRow) -> Void)?
    var configureTabExport: ((NSMenu, String) -> Void)?
    var onCloseWorkspaceTabs: (([String]) -> Void)?
    var onRenameConversationTab: ((String) -> Void)?
    var onOpenAsEntry: ((String) -> Void)?
    var onRenameFile: ((String) -> Void)?
    var canRenameFile: (() -> Bool)?
    var onSearch: ((String) -> Void)?
    var onShowMarkdown: (() -> Void)?
    var onMarkdownTableRefresh: (() -> Void)?
    var onMarkdownTableError: ((String) -> Void)?
    var onBuild: (() -> Void)?
    var onDiagnostic: ((Diagnostic) -> Void)?
    var onExpandGroups: ((Bool) -> Void)?
    var onPriority: ((String, Bool) -> Void)?
    var onSidebarOrder: (([SidebarMode]) -> Void)?
    var onWorkspaceGeometry: (() -> Void)?
    var onPreviewDock: ((String, AdditionalPDFDocks.Destination) -> Bool)?
    var filterText: String { mode.usesProjectSearchField ? search.stringValue : listFilter.stringValue }

    struct TabDefinition: Equatable {
        let path: String
        let title: String
        var selected = false
        var changed = false
        var tooltip: String? = nil
        var showsPreview: Bool? = nil
        var isSource = false
        var isConversation = false
        var activity: PDFDockTab.Activity? = nil

        var key: String { isSource ? "texeed://source:" + path : path }
    }

    static func sourceTabKey(_ path: String) -> String { "texeed://source:" + path }

    static func sourcePath(forTabKey key: String) -> String? {
        let prefix = "texeed://source:"
        return key.hasPrefix(prefix) ? String(key.dropFirst(prefix.count)) : nil
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        baseWorkspace.clipsToBounds = true
        railHost.setAccessibilityIdentifier("TeXeed.SidebarRail")
        sidebarPane.setAccessibilityIdentifier("TeXeed.SidebarPanel")
        railHost.translatesAutoresizingMaskIntoConstraints = false
        sidebarPane.translatesAutoresizingMaskIntoConstraints = false
        sidebarDivider.translatesAutoresizingMaskIntoConstraints = false
        split.translatesAutoresizingMaskIntoConstraints = false
        additionalDocks.translatesAutoresizingMaskIntoConstraints = false
        registerForDraggedTypes([AdditionalPDFDocks.dragType])
        addSubview(additionalDocks)
        additionalDocks.setBaseWorkspace(baseWorkspace, host: dockWorkspace)
        additionalDocks.onDrop = { [weak self] path, target in self?.onPreviewDock?(path, target) ?? false }
        additionalDocks.onRemovedGroups = { [weak self] ids in
            guard let self else { return }
            for id in ids { dockEditors.removeValue(forKey: id) }
            if let lastSourceDockID, ids.contains(lastSourceDockID) { self.lastSourceDockID = nil }
        }
        additionalDocks.onShowSourcePreview = { [weak self] path in self?.showSourceTabPreview?(path) }
        additionalDocks.onRenameConversation = { [weak self] key in self?.onRenameConversationTab?(key) }
        additionalDocks.onBaseReorder = { [weak self] path, group, index in
            self?.reorderBaseTab(path, in: group, before: index) == true
        }
        additionalDocks.onBaseReorderFinished = { [weak self] group in self?.refreshBaseTabMenus(in: group) }
        additionalDocks.canDrag = { [weak self] path in
            guard let self else { return false }
            return tabLocation(owning: path) != nil
        }
        additionalDocks.baseTarget = { [weak self] location in self?.baseTabTarget(at: location) }
        additionalDocks.baseOwner = { [weak self] path in self?.baseTabLayout.group(owning: path) }
        additionalDocks.baseCount = { [weak self] group in self?.baseTabLayout[group].tabs.count ?? 0 }
        additionalDocks.canSplitBase = { [weak self] in
            guard let self else { return false }
            return baseTabLayout.left.tabs.isEmpty || baseTabLayout.right.tabs.isEmpty
        }
        dockWorkspace.addSubview(railHost)
        dockWorkspace.addSubview(sidebarPane)
        baseWorkspace.addSubview(split)
        dockWorkspace.addSubview(sidebarDivider)
        sidebarWidthConstraint = sidebarPane.widthAnchor.constraint(equalToConstant: expandedSidebarWidth - Self.railWidth)
        applySidebarWidth()
        baseSplitMinimumWidth = split.widthAnchor.constraint(greaterThanOrEqualToConstant: split.minimumWidth)
        split.trailingAnchor.constraint(equalTo: baseWorkspace.trailingAnchor).priorityActivate(.defaultHigh)
        NSLayoutConstraint.activate([
            railHost.leadingAnchor.constraint(equalTo: dockWorkspace.leadingAnchor),
            railHost.topAnchor.constraint(equalTo: dockWorkspace.topAnchor),
            railHost.bottomAnchor.constraint(equalTo: dockWorkspace.bottomAnchor),
            railHost.widthAnchor.constraint(equalToConstant: Self.railWidth),
            sidebarPane.leadingAnchor.constraint(equalTo: railHost.trailingAnchor),
            sidebarPane.topAnchor.constraint(equalTo: dockWorkspace.topAnchor),
            sidebarPane.bottomAnchor.constraint(equalTo: dockWorkspace.bottomAnchor),
            sidebarWidthConstraint,
            sidebarDivider.leadingAnchor.constraint(equalTo: sidebarPane.trailingAnchor, constant: -WorkspaceDivider.overlap),
            sidebarDivider.topAnchor.constraint(equalTo: dockWorkspace.topAnchor),
            sidebarDivider.bottomAnchor.constraint(equalTo: dockWorkspace.bottomAnchor),
            sidebarDivider.widthAnchor.constraint(equalToConstant: WorkspaceDivider.hitWidth),
            additionalDocks.leadingAnchor.constraint(equalTo: leadingAnchor),
            additionalDocks.trailingAnchor.constraint(equalTo: trailingAnchor),
            additionalDocks.topAnchor.constraint(equalTo: topAnchor),
            additionalDocks.bottomAnchor.constraint(equalTo: bottomAnchor),
            split.leadingAnchor.constraint(equalTo: baseWorkspace.leadingAnchor),
            baseSplitMinimumWidth,
            split.topAnchor.constraint(equalTo: baseWorkspace.topAnchor),
            split.bottomAnchor.constraint(equalTo: baseWorkspace.bottomAnchor)
        ])
        sidebarDivider.setAccessibilityIdentifier("TeXeed.SidebarDivider")
        sidebarDivider.currentPosition = { [weak self] in self?.expandedSidebarWidth ?? 0 }
        sidebarDivider.onMove = { [weak self] width in self?.resizeSidebar(to: width) }
        sidebarDivider.undoOnPress = { [weak self] in
            let width = self?.expandedSidebarWidth
            return { [weak self] in
                if let width { self?.resizeSidebar(to: width) }
            }
        }
        split.grip.undoOnPress = { [weak self] in
            let fraction = self?.split.leftFraction
            return { [weak self] in
                guard let self, let fraction else { return }
                split.restoreLeftFraction(fraction)
                onWorkspaceGeometry?()
            }
        }
        split.grip.onMove = { [weak self] position in
            guard let self else { return }
            let before = split.leftFraction
            split.setPosition(position)
            if before != split.leftFraction { onWorkspaceGeometry?() }
        }
        buildSidebar()
        buildEditor()
        buildPreview()
        applyTheme(dark: true)
    }

    required init?(coder: NSCoder) { nil }

    func applyTheme(dark: Bool) {
        palette = Palette(dark: dark)
        appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        for divider in [sidebarDivider, split.grip] {
            divider.line = palette.line
            divider.accent = palette.accent
            divider.needsDisplay = true
        }
        for view in [sidebarPane, railHost] + bars { paint(view, palette.sidebar) }
        (leftPreviewFooter as? PDFPreviewStatusBar)?.applyPalette(palette)
        (previewFooter as? PDFPreviewStatusBar)?.applyPalette(palette)
        leftTabsScroll.applyPalette(palette)
        rightTabsScroll.applyPalette(palette)
        paint(editorPane, palette.editor)
        paint(previewBody, palette.preview)
        for label in [noTab, previewStatus, leftPreviewStatus, emptyRows, sidebarTitle, priorityHeading, priorityHint] {
            label.textColor = palette.muted
        }
        for label in [status, cursor, rightCursor] { label.display(label.stringValue, color: palette.muted) }
        rightStatus.mirror(status)
        (sourceFooter as? SourceStatusBar)?.applyPalette(palette)
        (rightSourceFooter as? SourceStatusBar)?.applyPalette(palette)
        outputButton.display(expanded: outputExpanded, palette: palette)
        rightOutputButton.display(expanded: outputExpanded, palette: palette)
        for button in [markdownButton, rightMarkdownButton] { button.contentTintColor = palette.muted }
        table.backgroundColor = palette.sidebar
        logText.backgroundColor = palette.editor
        logText.textColor = palette.muted
        for source in sourceEditors { source.darkTheme = dark }
        aiPane.applyTheme(dark: dark)
        leftTabDefinitions = []
        rightTabDefinitions = []
        renderBaseTabHeaders()
        refreshRail()
        table.stopRevealingTitle()
        table.reloadData()
        rebuildPriority()
    }

    func setRows(_ newRows: [SidebarRow], empty: String) {
        if rows != newRows {
            table.stopRevealingTitle()
            rows = newRows
            table.reloadData()
        }
        emptyRows.stringValue = rows.isEmpty ? empty : ""
        emptyRows.isHidden = !rows.isEmpty
    }

    func showsExpandedFileDirectory(_ path: String) -> Bool {
        rows.contains { $0.group == path && $0.expanded }
    }

    func setFileHeading(_ name: String) {
        fileHeading = name
        if mode == .files { sidebarTitle.stringValue = name }
    }

    func setPriority(_ paths: [String]) {
        guard favorites != paths else { return }
        favorites = paths
        rebuildPriority()
    }

    func setSidebarOrder(_ order: [SidebarMode]) {
        var seen: Set<SidebarMode> = []
        let next = (order + SidebarMode.allCases).filter { seen.insert($0).inserted }
        guard next != sidebarOrder else { return }
        sidebarOrder = next
        for (index, mode) in next.enumerated() {
            let button = railButtons[mode.rawValue]
            if rail.arrangedSubviews[index] !== button {
                rail.insertArrangedSubview(button, at: index)
            }
        }
    }

    func showEditor(path: String?, text: String, language: String, wrap: Bool, editable: Bool = true) {
        editor.wordWrap = wrap
        editor.isEditable = path != nil && editable
        editor.isHidden = path == nil
        noTab.isHidden = path != nil
        if language != "Markdown" {
            showingMarkdown = false
            markdown?.isHidden = true
            preview.isHidden = isShowingAI || isShowingAISettings
        }
        if let path, editorPath != path || editorContent != text {
            editor.openDocument(path: path, text: text)
        }
        if path == nil {
            if editorPath != nil { editor.clearDocument() }
            editorPath = nil
        }
        else { editorPath = path }
        editorContent = text
        updateCursor(language: language)
    }

    func updateCursor(language: String) {
        guard lastSourceDockID == nil else { return }
        let location = editor.location
        let target = lastSourceGroup == .left ? cursor : rightCursor
        let label = editor.documentPath == nil ? "未打开文件" : "行 \(location.line)，列 \(location.column)  ·  \(language)"
        target.display(label, color: palette.muted)
    }

    var isEditingMarkdownTable: Bool { markdownTable?.isEditing == true || sourceEditors.contains(where: \.isEditingMarkdownCell) }
    var markdownPresentation: NSView? { markdown }
    var hasPendingMarkdownEdit: Bool { markdownTable?.hasPendingEdit == true || sourceEditors.contains(where: \.hasPendingMarkdownCell) }

    func flushMarkdownTable() async {
        await markdownTable?.flush()
        for source in sourceEditors where source.hasPendingMarkdownCell { await source.flushMarkdownCell() }
    }

    func displayMarkdown(html: String?, formulas: [MarkdownFormula] = [], tables: [MarkdownTable] = [], source: URL) {
        showingMarkdown = html != nil
        preview.isHidden = showingMarkdown || isShowingAI || isShowingAISettings
        guard let html else {
            markdown?.isHidden = true
            markdownTable?.load([])
            return
        }
        if markdown == nil {
            let config = WKWebViewConfiguration()
            config.defaultWebpagePreferences.allowsContentJavaScript = false
            config.websiteDataStore = .nonPersistent()
            let web = WKWebView(frame: .zero, configuration: config)
            web.navigationDelegate = self
            addPinned(web, to: previewBody)
            markdown = web
            markdownTable = MarkdownTableEditor(web: web, overlay: previewBody, source: editor)
            markdownTable?.onRefresh = { [weak self] in self?.onMarkdownTableRefresh?() }
            markdownTable?.onError = { [weak self] in self?.onMarkdownTableError?($0) }
        }
        markdown?.isHidden = isShowingAI || isShowingAISettings
        markdownTable?.load(tables)
        let css = palette.dark ? "color:#fff1f3;background:#2c2525" : "color:#24292f;background:#fff"
        let mathStyle = formulas.isEmpty ? "" : MathRenderer.css
        let body = MathRenderer.render(html, formulas: formulas)
        // Markdown files are user content. Local assets can be shown without allowing network loads.
        markdown?.loadHTMLString("""
        <html lang="zh"><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src file: data:; font-src data:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
        <style>
        body{\(css);font:16px/1.7 -apple-system,sans-serif;margin:32px;overflow-wrap:anywhere}
        pre{overflow:auto;padding:12px}code,pre{background:rgba(128,128,128,.16);font-family:ui-monospace,monospace}
        table{border-collapse:collapse;display:block;overflow:auto}th,td{border:1px solid #8886;padding:4px 9px}
        [data-texeed-table]{cursor:text}
        .texeed-edit-display{display:block}
        th[data-texeed-table]>p,td[data-texeed-table]>p{margin:0}
        img{max-width:100%}a{color:#489be5}
        \(mathStyle)
        </style></head><body>\(body)</body></html>
        """, baseURL: source.deletingLastPathComponent())
    }

    func setTabs(_ tabs: [TabDefinition], selection: @escaping (String) -> Void, close: @escaping (String) -> Void, show: @escaping (String) -> Void) {
        sourceCatalog = tabs.map { tab in
            var source = tab
            source.isSource = true
            return source
        }
        selectSourceTab = selection
        closeSourceTab = close
        showSourceTabPreview = show
    }

    func setPreviewTabs(_ tabs: [TabDefinition], placingNewTabsIn: WorkspaceTabGroup? = nil,
                        selection: @escaping (String) -> Void, close: @escaping (String) -> Void) {
        let ordered = primaryPreviewOrder.compactMap { order in tabs.first { $0.path == order } }
        let ranked = Set(primaryPreviewOrder)
        previewCatalog = ordered + tabs.filter { !ranked.contains($0.path) }
        selectPreviewTab = selection
        closePreviewTab = close
        reconcileBaseTabs(placingNewTabsIn: placingNewTabsIn)
        refreshDockTabHeaders()
    }

    func restorePrimaryPreviewOrder(_ paths: [String]) {
        var seen = Set<String>()
        primaryPreviewOrder = paths.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    func restoreBaseTabLayout(_ saved: WorkspaceTabLayout) {
        for group in WorkspaceTabGroup.allCases {
            for key in saved[group].tabs {
                if let path = Self.sourcePath(forTabKey: key), let old = baseTabLayout.group(owning: key), old != group {
                    sourceEditor(in: old).moveDocument(path, to: sourceEditor(in: group))
                }
            }
        }
        baseTabLayout = saved
        if let active = saved[saved.focused].active, Self.sourcePath(forTabKey: active) != nil {
            lastSourceGroup = saved.focused
            lastSourceDockID = nil
            moveOutput(to: saved.focused)
        }
        renderBaseTabHeaders()
    }

    func adjacentTab(in location: WorkspaceTabLocation, direction: Int, wrapping: Bool) -> String? {
        let ordered = tabs(in: location)
        let active = activeTab(in: location)
        if let adjacent = WorkspaceTabStrip.adjacentTab(in: ordered, active: active, direction: direction) { return adjacent }
        guard wrapping, ordered.count > 1, active != nil else { return nil }
        return direction > 0 ? ordered.first : ordered.last
    }

    @discardableResult
    func switchTab(in location: WorkspaceTabLocation, direction: Int, wrapping: Bool, focusTitle: Bool = false) -> Bool {
        guard let key = adjacentTab(in: location, direction: direction, wrapping: wrapping) else { return false }
        switch location {
        case .base: selectBaseTabFromHeader(key)
        case .dock: additionalDocks.onSelect?(key)
        }
        if focusTitle, Self.sourcePath(forTabKey: key) == nil, activeTab(in: location) == key {
            switch location {
            case let .base(group): (group == .left ? leftTabsScroll : rightTabsScroll).focusTitle(for: key)
            case let .dock(id): additionalDocks.focusTitle(for: key, in: id)
            }
        }
        return true
    }

    func focusDividerLeftOfGraph(_ source: NSView) -> Bool {
        guard case .base(.right)? = tabLocation(containing: source),
              !split.grip.isHiddenOrHasHiddenAncestor else { return false }
        return window?.makeFirstResponder(split.grip) == true
    }

    func moveFromRelationship(_ source: NSView, reverse: Bool) -> Bool {
        guard let window, let location = tabLocation(containing: source) else { return false }
        if reverse {
            guard let key = activeTab(in: location) else { return false }
            switch location {
            case let .base(group): (group == .left ? leftTabsScroll : rightTabsScroll).focusTitle(for: key)
            case let .dock(id): additionalDocks.focusTitle(for: key, in: id)
            }
            return (window.firstResponder as? PDFDockTab)?.tabKey == key
        }
        let divider = sidebarDivider.isHiddenOrHasHiddenAncestor ? split.grip : sidebarDivider
        return !divider.isHiddenOrHasHiddenAncestor && window.makeFirstResponder(divider)
    }

    func activeBaseTab(in group: WorkspaceTabGroup) -> String? { baseTabLayout[group].active }

    var dockTabLocations: [WorkspaceTabLocation] { additionalDocks.layoutState?.groups.map { .dock($0.id) } ?? [] }

    func tabLocation(owning key: String) -> WorkspaceTabLocation? {
        if let id = additionalDocks.layoutState?.group(containing: key)?.id { return .dock(id) }
        return baseTabLayout.group(owning: key).map(WorkspaceTabLocation.base)
    }

    func tabLocation(containing responder: NSResponder?) -> WorkspaceTabLocation? {
        var focused = responder as? NSView
        if let editor = focused as? NSTextView, editor.isFieldEditor { focused = editor.delegate as? NSView }
        guard let focused, !focused.isHiddenOrHasHiddenAncestor else { return nil }
        if let id = additionalDocks.group(containing: focused) { return .dock(id) }
        if focused.isDescendant(of: editorPane) { return .base(.left) }
        if focused.isDescendant(of: primaryPreviewPane) { return .base(.right) }
        return nil
    }

    func activeTab(in location: WorkspaceTabLocation) -> String? {
        switch location {
        case let .base(group): activeBaseTab(in: group)
        case let .dock(id): additionalDocks.layoutState?.group(id: id)?.active
        }
    }

    func tabs(in location: WorkspaceTabLocation) -> [String] {
        switch location {
        case let .base(group): baseTabLayout[group].tabs
        case let .dock(id): additionalDocks.layoutState?.group(id: id)?.tabs ?? []
        }
    }

    func forgetBaseTabs(_ keys: Set<String>) {
        baseTabLayout.close(keys)
    }

    func activeTab(atWindowPoint point: NSPoint) -> String? {
        if let dock = additionalDocks.activeTab(atWindowPoint: point) { return dock }
        for (group, body) in [(WorkspaceTabGroup.left, editorBody), (.right, rightSourceBody), (.right, previewBody)]
        where !body.isHiddenOrHasHiddenAncestor && body.bounds.contains(body.convert(point, from: nil)) {
            return activeBaseTab(in: group)
        }
        return nil
    }

    @discardableResult
    func activateBaseTab(_ path: String) -> WorkspaceTabGroup? {
        guard let group = baseTabLayout.activate(path) else { return nil }
        if Self.sourcePath(forTabKey: path) != nil {
            lastSourceGroup = group
            lastSourceDockID = nil
            moveOutput(to: group)
        }
        renderBaseTabHeaders()
        return group
    }

    func placeBaseTab(_ path: String, in group: WorkspaceTabGroup, at index: Int?, split: Bool = false) {
        let other: WorkspaceTabGroup = group == .left ? .right : .left
        let sourceWasHere = split && baseTabLayout.group(owning: path) == group && baseTabLayout[other].tabs.isEmpty
        if sourceWasHere {
            for key in baseTabLayout[group].tabs where key != path {
                if let file = Self.sourcePath(forTabKey: key) { sourceEditor(in: group).moveDocument(file, to: sourceEditor(in: other)) }
            }
            baseTabLayout[other] = baseTabLayout[group]
            baseTabLayout[group] = .init()
        }
        if !sourceWasHere, let old = baseTabLayout.group(owning: path), old != group,
           let file = Self.sourcePath(forTabKey: path) {
            sourceEditor(in: old).moveDocument(file, to: sourceEditor(in: group))
        }
        baseTabLayout.move(path, to: group, index: index)
        primaryPreviewOrder = baseTabLayout.right.tabs
        if Self.sourcePath(forTabKey: path) != nil {
            lastSourceGroup = group
            lastSourceDockID = nil
            moveOutput(to: group)
        }
        renderBaseTabHeaders()
    }

    private func reorderBaseTab(_ path: String, in group: WorkspaceTabGroup, before index: Int) -> Bool {
        let keys = baseTabLayout[group].tabs
        let strip = group == .left ? leftTabs : rightTabs
        let arranged = strip.arrangedSubviews
        guard arranged.count == keys.count, let move = WorkspaceTabReorder(key: path, before: index, tabs: keys) else { return false }
        let chip = arranged[move.from]
        strip.removeArrangedSubview(chip)
        strip.insertArrangedSubview(chip, at: move.to)
        move.apply(to: &baseTabLayout[group].tabs)
        if group == .left {
            move.apply(to: &leftTabDefinitions)
        } else {
            move.apply(to: &rightTabDefinitions)
            primaryPreviewOrder = baseTabLayout.right.tabs
        }
        strip.layoutSubtreeIfNeeded()
        return true
    }

    private func refreshBaseTabMenus(in group: WorkspaceTabGroup) {
        let keys = baseTabLayout[group].tabs
        let strip = group == .left ? leftTabs : rightTabs
        for (position, view) in strip.arrangedSubviews.enumerated() where keys.indices.contains(position) {
            guard let chip = view as? NSStackView else { continue }
            let menu = baseTabMenu(keys: keys, position: position)
            chip.menu = menu
            for button in chip.arrangedSubviews { button.menu = menu }
        }
    }

    private func closeBaseTab(_ key: String) {
        if let source = Self.sourcePath(forTabKey: key) { closeSourceTab?(source) }
        else { closePreviewTab?(key) }
    }

    func renameBaseTab(_ old: String, to next: String) {
        for (previous, replacement) in [(old, next), (Self.sourceTabKey(old), Self.sourceTabKey(next))] {
            if let group = baseTabLayout.group(owning: previous),
               let offset = baseTabLayout[group].tabs.firstIndex(of: previous) {
                baseTabLayout[group].tabs[offset] = replacement
                if baseTabLayout[group].active == previous { baseTabLayout[group].active = replacement }
            }
            primaryPreviewOrder = primaryPreviewOrder.map { $0 == previous ? replacement : $0 }
        }
    }

    func sourceEditor(in group: WorkspaceTabGroup) -> SourceEditor { group == .left ? leftEditor : rightEditor }

    func sourceEditor(in location: WorkspaceTabLocation) -> SourceEditor {
        switch location {
        case let .base(group): sourceEditor(in: group)
        case let .dock(id): ensureDockSourceEditor(id)
        }
    }

    func ensureDockSourceEditor(_ id: String) -> SourceEditor {
        if let source = dockEditors[id] { return source }
        let source = SourceEditor(frame: .zero)
        source.darkTheme = palette.dark
        source.applySourceFont(sourceFontPreferences)
        dockEditors[id] = source
        onDockSourceEditor?(source)
        return source
    }

    func activateDockSourceEditor(_ id: String) {
        _ = ensureDockSourceEditor(id)
        lastSourceDockID = id
    }

    func applySourceFont(_ preferences: SourceFontPreferences) {
        sourceFontPreferences = preferences
        for source in sourceEditors { source.applySourceFont(preferences) }
    }

    func pdfPreview(in group: WorkspaceTabGroup) -> PDFPreview { group == .left ? leftPreview : preview }

    func showBaseTab(in group: WorkspaceTabGroup, view: NSView?) {
        let footer = (group == .left ? leftPreviewFooter : previewFooter) as? PDFPreviewStatusBar
        footer?.bind(view as? PDFPreview)
        if view !== pdfPreview(in: group) { pdfPreview(in: group).suspendTabReading() }
        let host = group == .left ? editorBody : (view is SourceEditor ? rightSourceBody : previewBody)
        for child in host.subviews where child !== view && child !== noTab &&
            !(group == .right && child is PDFPreview) {
            child.isHidden = true
        }
        if let view {
            if view.superview !== host {
                view.removeFromSuperview()
                addPinned(view, to: host)
            }
            view.isHidden = false
        }
        let source = view is SourceEditor
        if group == .right {
            // A non-active PDF keeps its last layout while the source owns this row.
            for child in previewBody.subviews where child is PDFPreview { child.isHidden = child !== view }
            previewBody.isHidden = source
            rightSourceBody.isHidden = !source
        }
        if source { visibleSourceGroups.insert(group) }
        else { visibleSourceGroups.remove(group) }
        updateOutputVisibility()
        (view as? PDFPreview)?.resumeTabReading()
        let pdf = view is PDFPreview
        if group == .left {
            noTab.isHidden = view != nil
            sourceFooter?.isHidden = !source
            leftPreviewFooter?.isHidden = !pdf
        } else {
            previewFooter?.isHidden = !pdf && view !== markdown
            (previewFooter as? PDFPreviewStatusBar)?.setPDFChrome(pdf)
            rightSourceFooter?.isHidden = !source
        }
    }

    func updateBaseVisibility() {
        let hasRight = !baseTabLayout.right.tabs.isEmpty || showingMarkdown
        let hasLeft = !baseTabLayout.left.tabs.isEmpty || !hasRight
        if editorPane.isHidden == hasLeft || previewPane.isHidden == hasRight {
            editorPane.isHidden = !hasLeft
            previewPane.isHidden = !hasRight
            primaryPreviewPane.isHidden = !hasRight
            showsPreview = hasRight
            updateBaseSplitWidth()
        }
        additionalDocks.setBaseHasTabs(!baseTabLayout.left.tabs.isEmpty || !baseTabLayout.right.tabs.isEmpty)
    }

    func showSourceTab(in group: WorkspaceTabGroup, path: String, text: String, wrap: Bool, editable: Bool) {
        let source = sourceEditor(in: group)
        source.wordWrap = wrap
        source.isEditable = editable
        if source.documentPath != path || source.text != text { source.openDocument(path: path, text: text) }
        updateMarkdownButton(in: group)
        showBaseTab(in: group, view: source)
    }

    func showDockTab(_ id: String, view: NSView?) { additionalDocks.showTab(in: id, view: view) }

    func showDockSourceTab(_ id: String, path: String, text: String, wrap: Bool, editable: Bool) {
        let source = ensureDockSourceEditor(id)
        source.wordWrap = wrap
        source.isEditable = editable
        if source.documentPath != path || source.text != text { source.openDocument(path: path, text: text) }
        showDockTab(id, view: source)
    }

    func toggleSourceMarkdown() {
        if let id = lastSourceDockID, let source = dockEditors[id] {
            toggleSourceMarkdown(source, group: nil)
        } else {
            toggleSourceMarkdown(in: lastSourceGroup)
        }
    }

    private func toggleSourceMarkdown(in group: WorkspaceTabGroup) {
        toggleSourceMarkdown(sourceEditor(in: group), group: group)
    }

    private func toggleSourceMarkdown(_ source: SourceEditor, group: WorkspaceTabGroup?) {
        if source.hasPendingMarkdownCell {
            let path = source.documentPath
            Task { [weak self, weak source] in
                await source?.flushMarkdownCell()
                if let source, source.documentPath == path { self?.toggleSourceMarkdown(source, group: group) }
            }
            return
        }
        source.toggleMarkdownPresentation()
        if let group { updateMarkdownButton(in: group) }
    }

    private func updateMarkdownButton(in group: WorkspaceTabGroup) {
        let source = sourceEditor(in: group)
        let button = group == .left ? markdownButton : rightMarkdownButton
        let suffix = source.documentPath.map { URL(fileURLWithPath: $0).pathExtension.lowercased() }
        button.isHidden = suffix != "md" && suffix != "markdown"
        button.title = source.isPresentingMarkdown ? "就地编辑" : "源码"
        button.toolTip = source.markdownModeActionTitle + "（⌘/）"
        button.setAccessibilityLabel(source.markdownModeActionTitle)
    }

    private func reconcileBaseTabs(placingNewTabsIn: WorkspaceTabGroup? = nil) {
        let docked = Set(additionalDocks.paths)
        let sources = docked.isEmpty ? sourceCatalog : sourceCatalog.filter { !docked.contains($0.key) }
        let previews = docked.isEmpty ? previewCatalog : previewCatalog.filter { !docked.contains($0.key) }
        baseTabLayout.reconcile(sources: sources.map(\.key), previews: previews.map(\.key),
                                preferredSource: sources.first(where: { $0.selected })?.key,
                                preferredPreview: previews.first(where: { $0.selected })?.key,
                                placingNewTabsIn: placingNewTabsIn)
        renderBaseTabHeaders()
    }

    func refreshDockTabHeaders() {
        guard !additionalDocks.paths.isEmpty else { return }
        let catalog = Dictionary((sourceCatalog + previewCatalog).map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        additionalDocks.setTabDefinitions(catalog)
    }

    private func renderBaseTabHeaders() {
        let catalog = Dictionary((sourceCatalog + previewCatalog).map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        for group in WorkspaceTabGroup.allCases {
            let next = baseTabLayout[group].tabs.compactMap { key -> TabDefinition? in
                guard var tab = catalog[key] else { return nil }
                tab.selected = baseTabLayout[group].active == key
                return tab
            }
            let previous = group == .left ? leftTabDefinitions : rightTabDefinitions
            guard previous != next else { continue }
            if group == .left { leftTabDefinitions = next } else { rightTabDefinitions = next }
            let strip = group == .left ? leftTabs : rightTabs
            renderTabs(next, in: strip, selection: { [weak self] key in self?.selectBaseTabFromHeader(key) },
                       close: { [weak self] key in self?.closeBaseTab(key) },
                       show: { [weak self] path in self?.showSourceTabPreview?(path) })
            if let index = next.firstIndex(where: { $0.selected }),
               next[index] != previous.first(where: { $0.selected }) {
                let scroll = group == .left ? leftTabsScroll : rightTabsScroll
                scroll.revealAfterLayout(strip.arrangedSubviews[index])
            }
        }
    }

    private func selectBaseTabFromHeader(_ key: String) {
        if let source = Self.sourcePath(forTabKey: key) { selectSourceTab?(source) }
        else {
            activateBaseTab(key)
            selectPreviewTab?(key)
        }
    }

    func focusBaseTabHeader(_ key: String) {
        guard let group = baseTabLayout.group(owning: key) else { return }
        let strip = group == .left ? leftTabs : rightTabs
        for case let chip as WorkspaceTabChip in strip.arrangedSubviews where chip.workspaceTabKey == key {
            if let tab = chip.arrangedSubviews.compactMap({ $0 as? PDFDockTab }).first {
                window?.makeFirstResponder(tab)
            }
            break
        }
    }

    // The outer left corners lie over the project sidebar.
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { additionalDocks.draggingEntered(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { additionalDocks.draggingUpdated(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { additionalDocks.draggingExited(sender) }
    override func draggingEnded(_ sender: NSDraggingInfo) { additionalDocks.draggingEnded(sender) }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { additionalDocks.performDragOperation(sender) }

    private func baseTabTarget(at location: CGPoint) -> (group: WorkspaceTabGroup, index: Int?, frame: CGRect)? {
        for group in WorkspaceTabGroup.allCases where !baseTabLayout[group].tabs.isEmpty {
            let view = group == .left ? editorPane : primaryPreviewPane
            guard !view.isHiddenOrHasHiddenAncestor, view.bounds.contains(view.convert(location, from: nil)) else { continue }
            let scroll = group == .left ? leftTabsScroll : rightTabsScroll
            let index = scroll.insertionIndex(at: location)
            return (group, index, index.map { scroll.insertionMarker($0, in: additionalDocks) }
                    ?? view.convert(view.bounds, to: additionalDocks))
        }
        return nil
    }

    func showAI(_ showing: Bool, settings: Bool = false) {
        isShowingAI = showing
        isShowingAISettings = settings
        let hasAlternative = showing || settings
        if hasAlternative { markdownTable?.dismiss() }
        aiPane.isHidden = !showing
        aiSettingsHost.isHidden = !settings
        preview.isHidden = hasAlternative || showingMarkdown
        markdown?.isHidden = hasAlternative || !showingMarkdown
        previewFooter?.isHidden = hasAlternative
    }

    func hostAISettings(_ settings: AISettingsView) {
        guard settings.superview !== aiSettingsHost else { return }
        settings.removeFromSuperview()
        addPinned(settings, to: aiSettingsHost)
    }

    func setPreviewStatus(_ text: String, in group: WorkspaceTabGroup = .right) {
        ((group == .left ? leftPreviewFooter : previewFooter) as? PDFPreviewStatusBar)?.text = text
    }

    func setPrimaryPreviewVisible(_ visible: Bool) {
        primaryPreviewPane.isHidden = !visible
    }

    func dockFraction() -> Double? {
        additionalDocks.layoutState?.outerRatio
    }

    func sidebarWidth() -> Double { expandedSidebarWidth }

    var baseSplitLeftFraction: Double { split.persistentLeftFraction }

    func restoreBaseSplitLeftFraction(_ saved: Double?) { split.restoreLeftFraction(saved) }

    // WPF traverses the right tab headers before the two splitters. Close buttons are not Tab stops.
    func advanceHistoryFocus(from source: NSView) -> Bool {
        guard let window else { return false }
        let startsHere = source is AIHistoryView
        guard startsHere || source === sidebarDivider || source === split.grip ||
              source.isDescendant(of: rightTabs) else { return false }
        let left = editorBody.subviews.contains { $0 is AIHistoryView && !$0.isHiddenOrHasHiddenAncestor }
        guard startsHere || left || previewBody.subviews.contains(where: {
            $0 is AIHistoryView && !$0.isHiddenOrHasHiddenAncestor
        }) else { return false }
        if left && (startsHere || source.isDescendant(of: rightTabs)) {
            var found = startsHere
            for case let chip as WorkspaceTabChip in rightTabs.arrangedSubviews where !chip.isHiddenOrHasHiddenAncestor {
                for case let stop as NSButton in chip.arrangedSubviews.dropLast() where stop.isEnabled && !stop.isHidden {
                    if found {
                        guard window.makeFirstResponder(stop) else { return false }
                        rightTabsScroll.revealAfterLayout(chip)
                        return true
                    }
                    if stop === source { found = true }
                }
            }
            if !found { return false }
        }
        if source !== sidebarDivider && source !== split.grip && !sidebarDivider.isHiddenOrHasHiddenAncestor {
            return window.makeFirstResponder(sidebarDivider)
        }
        guard !split.grip.isHiddenOrHasHiddenAncestor else { return false }
        return source === split.grip || window.makeFirstResponder(split.grip)
    }


    func restoreSidebar(visible: Bool, width: Double?) {
        if showsSidebar != visible { setSidebar(visible, notify: false) }
        expandedSidebarWidth = width.flatMap { $0.isFinite ? min(1000, max(Self.sidebarMinimum, $0)) : nil } ?? 294
        applySidebarWidth()
    }

    var sidebarVisible: Bool { showsSidebar }

    func setStatus(_ text: String, building _: Bool, available: Bool) {
        status.display(text, color: palette.muted)
        rightStatus.mirror(status)
        status.toolTip = text
        rightStatus.toolTip = text
        outputAvailable = available
        outputButton.isHidden = !available
        rightOutputButton.isHidden = !available
        if !available && outputExpanded { setOutputVisible(false) }
    }

    func setLogs(_ compilation: Compilation?) {
        let hasErrors = compilation?.hasErrors ?? false
        outputButton.displayCompileErrors(hasErrors)
        rightOutputButton.displayCompileErrors(hasErrors)
        let newLog = compilation?.log ?? ""
        if logText.string != newLog {
            logText.string = newLog
            for view in diagnosticStack.arrangedSubviews { diagnosticStack.removeArrangedSubview(view); view.removeFromSuperview() }
            for diagnostic in compilation?.diagnostics ?? [] {
                let button = ActionButton(diagnostic.message) { [weak self] in self?.onDiagnostic?(diagnostic) }
                button.alignment = .left
                button.toolTip = "\(diagnostic.path):\(diagnostic.line)"
                diagnosticStack.addArrangedSubview(button)
            }
        }
    }

    private func updateBaseSplitWidth() {
        baseSplitMinimumWidth.constant = split.minimumWidth
        split.arrangePanes()
    }

    private func applySidebarWidth() {
        dockWorkspace.sidebarWidth = showsSidebar ? expandedSidebarWidth + WorkspaceDivider.lineWidth : Self.railWidth
        sidebarWidthConstraint.constant = showsSidebar ? expandedSidebarWidth - Self.railWidth : 0
    }

    private func resizeSidebar(to width: CGFloat) {
        let bounded = max(Self.sidebarMinimum, width)
        guard bounded != expandedSidebarWidth else { return }
        expandedSidebarWidth = bounded
        applySidebarWidth()
        onWorkspaceGeometry?()
    }

    func toggleSidebar() {
        let focusWasOnRail = !showsSidebar && (window?.firstResponder as? NSView)?.isDescendant(of: railHost) == true
        setSidebar(!showsSidebar, notify: true)
        if focusWasOnRail { focusSidebarPanel() }
    }

    private func focusSidebarPanel() {
        guard let window else { return }
        if !sidebarTreeActions.isHidden, let first = sidebarTreeActions.arrangedSubviews.first,
           window.makeFirstResponder(first) { return }
        let field = mode.usesProjectSearchField ? search : listFilter
        if !field.isHidden, window.makeFirstResponder(field) { return }
        window.makeFirstResponder(table)
    }

    private func setSidebar(_ visible: Bool, notify: Bool) {
        if !visible { table.stopRevealingTitle() }
        let responder = window?.firstResponder
        let focusWasInPanel = (responder as? NSView)?.isDescendant(of: sidebarPane) == true
        showsSidebar = visible
        sidebarPane.isHidden = !visible
        sidebarDivider.isHidden = !visible
        applySidebarWidth()
        if !visible, focusWasInPanel {
            let preferred = editor
            let source = !preferred.isDescendant(of: self) || preferred.isHiddenOrHasHiddenAncestor
                ? sourceEditors.first(where: { $0.isDescendant(of: self) && !$0.isHiddenOrHasHiddenAncestor && $0.isEditable })
                : preferred
            if let source, source.isEditable {
                source.focus()
            } else if window?.firstResponder === responder {
                window?.makeFirstResponder(nil)
            }
        }
        refreshRail()
        if notify { onWorkspaceGeometry?() }
    }

    func setPreviewVisible(_ show: Bool) {
        guard showsPreview != show else { return }
        showsPreview = show
        previewPane.isHidden = !show
        updateBaseSplitWidth()
    }

    func toggleOutput() {
        toggleOutput(in: nil)
    }

    private func toggleOutput(in group: WorkspaceTabGroup?) {
        guard outputAvailable else { return }
        if let group { moveOutput(to: group) }
        setOutputVisible(!outputExpanded)
    }

    private func setOutputVisible(_ visible: Bool) {
        outputExpanded = visible
        updateOutputVisibility()
    }

    private func moveOutput(to group: WorkspaceTabGroup) {
        guard let stack = sourceStacks[group] else { return }
        if outputHost.superview !== stack {
            NSLayoutConstraint.deactivate(logMountConstraints)
            logHeight?.isActive = false
            if let previous = outputHost.superview as? NSStackView { previous.removeArrangedSubview(outputHost) }
            outputHost.removeFromSuperview()
            // One compiler-output view follows the source; selected page and scroll state move with it.
            outputHost.isHidden = true
            let body = group == .left ? editorBody : rightSourceBody
            guard let position = stack.arrangedSubviews.firstIndex(where: { $0 === body }) else { return }
            stack.insertArrangedSubview(outputHost, at: position + 1)
            logMountConstraints = [outputHost.widthAnchor.constraint(equalTo: stack.widthAnchor)]
            logHeight = outputHost.heightAnchor.constraint(equalToConstant: Self.compileOutputHeight)
            NSLayoutConstraint.activate(logMountConstraints)
        }
        logGroup = group
        updateOutputVisibility()
    }

    private func updateOutputVisibility() {
        let hidden = !outputExpanded || !visibleSourceGroups.contains(logGroup)
        if hidden {
            logHeight?.isActive = false
            if !outputHost.isHidden { outputHost.isHidden = true }
        } else {
            if outputHost.isHidden { outputHost.isHidden = false }
            if logHeight?.isActive == false { logHeight?.isActive = true }
        }
        outputButton.display(expanded: outputExpanded, palette: palette)
        rightOutputButton.display(expanded: outputExpanded, palette: palette)
    }

    func changeMode(_ next: SidebarMode, notify: Bool = true) {
        outlineMouseClick = nil
        table.stopRevealingTitle()
        table.revealsClippedTitles = next == .outline || next == .bookmarks
        table.projectFileMenu = next == .files ? { [weak self] row in
            guard let self, rows.indices.contains(row), let path = rows[row].path else { return nil }
            return fileContextMenu(path)
        } : nil
        if !mode.usesProjectSearchField { localFilter[mode] = listFilter.stringValue }
        mode = next
        sidebarTitle.stringValue = next == .files ? fileHeading : next.title
        priorityZone.isHidden = next != .files
        let projectSearch = next.usesProjectSearchField
        search.isHidden = !projectSearch
        sidebarLayout.alignment = projectSearch ? .centerX : .leading
        sidebarLayout.edgeInsets = projectSearch ? NSEdgeInsets(top: 10, left: 0, bottom: 6, right: 0)
                                                 : NSEdgeInsets(top: 9, left: 9, bottom: 6, right: 8)
        sidebarHeadingWidth.constant = projectSearch ? -28 : -17
        projectSearchHeadingHeight.isActive = projectSearch
        sidebarLayout.setCustomSpacing(projectSearch ? 10 : 6, after: sidebarHeading)
        sidebarLayout.setCustomSpacing(projectSearch ? 8 : 6, after: search)
        sidebarListWidth.constant = projectSearch ? -2 : -17
        sidebarListTop.constant = projectSearch ? 1 : 0
        sidebarTreeActions.isHidden = next != .outline && next != .files && next != .bookmarks
        listFilter.isHidden = !next.filterable || next.usesProjectSearchField
        listFilter.stringValue = localFilter[next] ?? ""
        listFilter.placeholderString = next == .files ? "搜索文件名…" : "搜索书签…"
        refreshRail()
        if notify {
            onMode?(next)
            if next == .search { window?.makeFirstResponder(search) }
        }
    }

    private func buildSidebar() {
        railHost.onDoubleClick = { [weak self] in self?.toggleSidebar() }
        rail.orientation = .vertical
        rail.alignment = .centerX
        rail.spacing = 4
        rail.edgeInsets = NSEdgeInsets(top: Self.railInset + rail.spacing / 2, left: Self.railInset,
                                     bottom: rail.spacing / 2, right: Self.railInset + 1)
        rail.translatesAutoresizingMaskIntoConstraints = false
        railHost.addSubview(rail)
        NSLayoutConstraint.activate([
            rail.leadingAnchor.constraint(equalTo: railHost.leadingAnchor),
            rail.trailingAnchor.constraint(equalTo: railHost.trailingAnchor),
            rail.topAnchor.constraint(equalTo: railHost.topAnchor)
        ])
        for item in SidebarMode.allCases {
            let button = ActionButton(item.title, symbol: item.glyph) { [weak self] in
                guard let self, !railPanSuppressClicks else { return }
                if showsSidebar, mode == item { toggleSidebar(); return }
                if !showsSidebar { setSidebar(true, notify: true) }
                changeMode(item)
            }
            button.tag = item.rawValue
            button.setAccessibilityIdentifier("TeXeed.Sidebar.\(item.key)")
            let move = NSPanGestureRecognizer(target: self, action: #selector(moveRailButton(_:)))
            button.addGestureRecognizer(move)
            button.widthAnchor.constraint(equalToConstant: 33).isActive = true
            button.heightAnchor.constraint(equalToConstant: Self.railButtonHeight).isActive = true
            railButtons.append(button)
            rail.addArrangedSubview(button)
        }
        let list = sidebarLayout
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 6
        list.edgeInsets = NSEdgeInsets(top: 9, left: 9, bottom: 6, right: 8)
        addPinned(list, to: sidebarPane)
        let heading = sidebarHeading
        heading.alignment = .centerY
        heading.orientation = .horizontal
        sidebarTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        heading.addArrangedSubview(sidebarTitle)
        heading.addArrangedSubview(NSView())
        let expand = ActionButton("全部展开", symbol: "chevron.down.2") { [weak self] in self?.onExpandGroups?(true) }
        let collapse = ActionButton("全部收起", symbol: "chevron.up.2") { [weak self] in self?.onExpandGroups?(false) }
        sidebarTreeActions.addArrangedSubview(expand)
        sidebarTreeActions.addArrangedSubview(collapse)
        sidebarTreeActions.spacing = 8
        heading.addArrangedSubview(sidebarTreeActions)
        list.addArrangedSubview(heading)
        sidebarHeadingWidth = heading.widthAnchor.constraint(equalTo: list.widthAnchor, constant: -17)
        sidebarHeadingWidth.isActive = true
        projectSearchHeadingHeight = heading.heightAnchor.constraint(equalToConstant: 26)
        search.delegate = self
        search.isHidden = true
        search.setAccessibilityLabel("搜索项目中的文字或标签")
        search.toolTip = "搜索项目中的文字或标签"
        search.heightAnchor.constraint(equalToConstant: 30.25).isActive = true
        listFilter.delegate = self
        listFilter.isHidden = true
        for field in [search, listFilter] {
            list.addArrangedSubview(field)
            field.widthAnchor.constraint(equalTo: heading.widthAnchor).isActive = true
        }
        configurePriority(in: list, widthOf: heading)
        let listBody = NSView()
        list.addArrangedSubview(listBody)
        sidebarListWidth = listBody.widthAnchor.constraint(equalTo: list.widthAnchor, constant: -17)
        sidebarListWidth.isActive = true
        listBody.setContentHuggingPriority(.defaultLow, for: .vertical)

        let scroll = SidebarListScroll()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("project"))
        column.minWidth = 20
        column.width = 230
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.autoresizingMask = [.width]
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.headerView = nil
        table.selectionHighlightStyle = .regular
        table.style = .plain
        table.rowHeight = 27
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(chooseRow)
        table.doubleAction = #selector(openRow)
        table.handleTreeKey = { [weak self] event in self?.handleTreeKey(event) == true }
        table.onKeyboardSelection = { [weak self] index in self?.openKeyboardFile(at: index) }
        table.setDraggingSourceOperationMask(.link, forLocal: true)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = table
        scroll.translatesAutoresizingMaskIntoConstraints = false
        listBody.addSubview(scroll)
        sidebarListTop = scroll.topAnchor.constraint(equalTo: listBody.topAnchor)
        NSLayoutConstraint.activate([scroll.leadingAnchor.constraint(equalTo: listBody.leadingAnchor),
                                     scroll.trailingAnchor.constraint(equalTo: listBody.trailingAnchor), sidebarListTop,
                                     scroll.bottomAnchor.constraint(equalTo: listBody.bottomAnchor)])
        emptyRows.font = .systemFont(ofSize: 12)
        emptyRows.translatesAutoresizingMaskIntoConstraints = false
        listBody.addSubview(emptyRows)
        NSLayoutConstraint.activate([
            emptyRows.leadingAnchor.constraint(equalTo: listBody.leadingAnchor, constant: 6),
            emptyRows.trailingAnchor.constraint(equalTo: listBody.trailingAnchor, constant: -6),
            emptyRows.topAnchor.constraint(equalTo: listBody.topAnchor, constant: 9)
        ])
    }

    private func configurePriority(in list: NSStackView, widthOf heading: NSView) {
        list.addArrangedSubview(priorityZone)
        priorityZone.widthAnchor.constraint(equalTo: heading.widthAnchor).isActive = true
        let size = priorityZone.heightAnchor.constraint(equalToConstant: 55)
        size.priorityActivate(.defaultHigh)
        priorityHeight = size
        priorityZone.isHidden = true
        priorityZone.acceptPath = { [weak self] path in self?.onPriority?(path, true) }
        let contents = NSStackView()
        contents.orientation = .vertical
        contents.alignment = .leading
        contents.edgeInsets = NSEdgeInsets(top: 3, left: 6, bottom: 6, right: 4)
        contents.spacing = 5
        addPinned(contents, to: priorityZone)
        priorityHeading.font = .systemFont(ofSize: 12, weight: .semibold)
        priorityHint.font = .systemFont(ofSize: 11)
        priorityHint.maximumNumberOfLines = 2
        contents.addArrangedSubview(priorityHeading)
        contents.addArrangedSubview(priorityHint)
        priorityHint.widthAnchor.constraint(equalTo: contents.widthAnchor, constant: -12).isActive = true
        priorityList.orientation = .vertical
        priorityList.alignment = .leading
        priorityList.spacing = 3
        priorityScroll.drawsBackground = false
        priorityScroll.hasVerticalScroller = true
        priorityScroll.documentView = priorityList
        priorityScroll.isHidden = true
        contents.addArrangedSubview(priorityScroll)
        priorityScroll.widthAnchor.constraint(equalTo: contents.widthAnchor, constant: -12).isActive = true
        let border = NSBox()
        border.boxType = .separator
        contents.addArrangedSubview(border)
        border.widthAnchor.constraint(equalTo: contents.widthAnchor, constant: -12).isActive = true
    }

    private func rebuildPriority() {
        for item in priorityList.arrangedSubviews { priorityList.removeArrangedSubview(item); item.removeFromSuperview() }
        priorityHint.isHidden = !favorites.isEmpty
        priorityScroll.isHidden = favorites.isEmpty
        priorityHeight?.constant = favorites.isEmpty ? 55 : CGFloat(min(5, favorites.count) * 23 + 34)
        priorityList.setFrameSize(NSSize(width: max(180, priorityZone.bounds.width - 12), height: CGFloat(favorites.count * 23)))
        for path in favorites {
            let title = URL(fileURLWithPath: path).lastPathComponent
            let button = ActionButton(title) { [weak self] in self?.onRow?(.init(title: title, path: path)) }
            button.contentTintColor = palette.muted
            button.toolTip = path
            button.heightAnchor.constraint(equalToConstant: 20).isActive = true
            button.menu = fileContextMenu(path)
            priorityList.addArrangedSubview(button)
        }
    }

    func cancelSidebarReorder() -> Bool {
        guard let saved = railStartingOrder else { return false }
        railStartingOrder = nil
        setSidebarOrder(saved)
        return true
    }

    @objc private func moveRailButton(_ gesture: NSPanGestureRecognizer) {
        guard let button = gesture.view as? NSButton, let mode = SidebarMode(rawValue: button.tag) else { return }
        switch gesture.state {
        case .began, .changed:
            if gesture.state == .began {
                railStartingOrder = sidebarOrder
                railPanSuppressClicks = true
            }
            guard railStartingOrder != nil, railHost.bounds.contains(gesture.location(in: railHost)) else { return }
            let y = gesture.location(in: rail).y
            let distFromTop = rail.isFlipped ? y - rail.bounds.minY : rail.bounds.maxY - y
            let rowHeight = Self.railButtonHeight + rail.spacing
            let index = min(sidebarOrder.count - 1, max(0, Int((distFromTop - Self.railInset) / rowHeight)))
            guard let from = sidebarOrder.firstIndex(of: mode), from != index else { return }
            var next = sidebarOrder
            next.remove(at: from)
            next.insert(mode, at: index)
            setSidebarOrder(next)
        case .ended:
            let point = gesture.location(in: railHost)
            if railHost.bounds.contains(point), let saved = railStartingOrder, sidebarOrder != saved {
                onSidebarOrder?(sidebarOrder)
                railStartingOrder = nil
            } else { _ = cancelSidebarReorder() }
            DispatchQueue.main.async { [weak self] in self?.railPanSuppressClicks = false }
        case .cancelled, .failed:
            _ = cancelSidebarReorder()
            railPanSuppressClicks = false
        default: break
        }
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        guard mode == .files, rows.indices.contains(row), let path = rows[row].path else { return nil }
        let item = NSPasteboardItem()
        item.setString(path, forType: .texeedProjectFile)
        return item
    }

    private func buildEditor() {
        let stack = paneStack(in: editorPane)
        sourceStacks[.left] = stack
        appendTabBar(leftTabsScroll, tabs: leftTabs, to: stack)
        append(editorBody, to: stack)
        editorBody.setContentHuggingPriority(.defaultLow, for: .vertical)
        addPinned(editor, to: editorBody)
        noTab.translatesAutoresizingMaskIntoConstraints = false
        editorBody.addSubview(noTab)
        NSLayoutConstraint.activate([noTab.centerXAnchor.constraint(equalTo: editorBody.centerXAnchor), noTab.centerYAnchor.constraint(equalTo: editorBody.centerYAnchor)])
        configureLogs()
        moveOutput(to: .left)

        sourceFooter = sourceStatusBar(in: stack, group: .left)
        let pdfFooter = PDFPreviewStatusBar(label: leftPreviewStatus)
        append(pdfFooter, to: stack)
        pdfFooter.heightAnchor.constraint(equalToConstant: PDFPreviewStatusBar.rowHeight).priorityActivate(.init(999))
        leftPreviewFooter = pdfFooter
        pdfFooter.isHidden = true
    }

    private func buildPreview() {
        addPinned(primaryPreviewPane, to: previewPane)
        let stack = paneStack(in: primaryPreviewPane)
        sourceStacks[.right] = stack
        appendTabBar(rightTabsScroll, tabs: rightTabs, to: stack)
        append(previewBody, to: stack)
        previewBody.setContentHuggingPriority(.defaultLow, for: .vertical)
        addPinned(preview, to: previewBody)
        addPinned(aiPane, to: previewBody)
        addPinned(aiSettingsHost, to: previewBody)
        rightSourceBody.setContentHuggingPriority(.defaultLow, for: .vertical)
        rightSourceBody.isHidden = true
        append(rightSourceBody, to: stack)
        aiPane.isHidden = true
        aiSettingsHost.isHidden = true
        let footer = PDFPreviewStatusBar(label: previewStatus)
        append(footer, to: stack)
        footer.heightAnchor.constraint(equalToConstant: PDFPreviewStatusBar.rowHeight).priorityActivate(.init(999))
        previewFooter = footer
        let source = sourceStatusBar(in: stack, group: .right)
        rightSourceFooter = source
        source.isHidden = true
    }

    private func sourceStatusBar(in stack: NSStackView, group: WorkspaceTabGroup) -> SourceStatusBar {
        let left = group == .left
        let bar = SourceStatusBar()
        let label = left ? status : rightStatus
        let output = left ? outputButton : rightOutputButton
        let mode = left ? markdownButton : rightMarkdownButton
        let caret = left ? cursor : rightCursor
        bar.setAccessibilityIdentifier(left ? "TeXeed.LeftSourceStatusBar" : "TeXeed.RightSourceStatusBar")
        label.setAccessibilityIdentifier("TeXeed.CompileStatus")
        caret.setAccessibilityIdentifier("TeXeed.SourceCursorStatus")
        output.configure(identifier: left ? "TeXeed.LeftCompileOutput" : "TeXeed.RightCompileOutput")
        output.fire = { [weak self] in self?.toggleOutput(in: group) }
        mode.fire = { [weak self] in self?.toggleSourceMarkdown(in: group) }
        bar.configure(status: label, output: output, mode: mode, cursor: caret)
        append(bar, to: stack)
        bar.heightAnchor.constraint(equalToConstant: Self.paneStatusHeight).priorityActivate(.init(999))
        return bar
    }

    private func configureLogs() {
        logs.tabViewType = .topTabsBezelBorder
        outputHost.clipsToBounds = true
        outputHost.setAccessibilityIdentifier("TeXeed.CompileOutput")
        outputHost.addSubview(logs)
        logs.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            logs.leadingAnchor.constraint(equalTo: outputHost.leadingAnchor),
            logs.trailingAnchor.constraint(equalTo: outputHost.trailingAnchor),
            logs.topAnchor.constraint(equalTo: outputHost.topAnchor, constant: -1),
            logs.bottomAnchor.constraint(equalTo: outputHost.bottomAnchor)
        ])
        let issues = NSTabViewItem(identifier: "issues")
        issues.label = "问题"
        let issuesScroll = NSScrollView()
        issuesScroll.hasVerticalScroller = true
        issuesScroll.drawsBackground = false
        diagnosticStack.orientation = .vertical
        diagnosticStack.alignment = .leading
        diagnosticStack.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 8, right: 8)
        issuesScroll.documentView = diagnosticStack
        issues.view = issuesScroll
        let all = NSTabViewItem(identifier: "log")
        all.label = "完整日志"
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        logText.isEditable = false
        logText.isRichText = false
        logText.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        logText.autoresizingMask = [.width]
        logText.isVerticallyResizable = true
        logText.textContainer?.widthTracksTextView = true
        scroll.documentView = logText
        all.view = scroll
        logs.addTabViewItem(issues)
        logs.addTabViewItem(all)
    }

    private func paneStack(in view: NSView) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        addPinned(stack, to: view)
        return stack
    }

    private func append(_ view: NSView, to stack: NSStackView, height: CGFloat? = nil) {
        stack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        if let height { view.heightAnchor.constraint(equalToConstant: height).priorityActivate(.defaultHigh) }
    }

    private func bar(in stack: NSStackView, height: CGFloat) -> NSStackView {
        let bar = NSStackView()
        bar.orientation = .horizontal
        bar.alignment = .centerY
        bar.spacing = 7
        bar.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 9)
        bars.append(bar)
        append(bar, to: stack)
        bar.heightAnchor.constraint(equalToConstant: height).priorityActivate(.init(999))
        return bar
    }

    private func appendTabBar(_ scroll: WorkspaceTabStrip, tabs: NSStackView, to stack: NSStackView) {
        let document = NSView()
        scroll.documentView = document
        scroll.items = tabs
        let group: WorkspaceTabGroup = scroll === leftTabsScroll ? .left : .right
        scroll.onSwitchTab = { [weak self] direction in
            guard let self else { return }
            let layout = baseTabLayout[group]
            if let key = WorkspaceTabStrip.adjacentTab(in: layout.tabs, active: layout.active, direction: direction) {
                selectBaseTabFromHeader(key)
            }
        }
        tabs.orientation = .horizontal
        tabs.alignment = .centerY
        tabs.spacing = 3
        tabs.edgeInsets = NSEdgeInsets(top: 0, left: 5, bottom: 0, right: 6)
        addPinned(tabs, to: document)
        document.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            document.heightAnchor.constraint(equalTo: scroll.contentView.heightAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor)
        ])
        bars.append(scroll)
        append(scroll, to: stack)
        scroll.heightAnchor.constraint(equalToConstant: Self.baseTabHeight).isActive = true
    }

    private func renderTabs(_ tabs: [TabDefinition], in stack: NSStackView, selection: @escaping (String) -> Void, close: @escaping (String) -> Void, show: ((String) -> Void)?) {
        for view in stack.arrangedSubviews { stack.removeArrangedSubview(view); view.removeFromSuperview() }
        for (position, item) in tabs.enumerated() {
            let closeTab = { close(item.key) }
            let chip = WorkspaceTabChip()
            chip.workspaceTabKey = item.key
            chip.closeTab = closeTab
            chip.orientation = .horizontal
            chip.alignment = .centerY
            chip.spacing = 1
            chip.edgeInsets = NSEdgeInsets(top: 0, left: 7, bottom: 0, right: 5)
            chip.heightAnchor.constraint(equalToConstant: 31).isActive = true
            paint(chip, item.selected ? palette.panel : palette.sidebar)
            chip.layer?.cornerRadius = 4
            let tab = PDFDockTab(path: item.key, title: item.title, tooltip: item.tooltip ?? item.path,
                                 changed: item.changed)
            tab.bindActivity(item.activity)
            tab.setTitleColor(item.selected ? palette.accent : palette.muted, lamp: palette.thinking)
            tab.activate = { selection(item.key) }
            if item.isConversation {
                tab.onDoubleClick = { [weak self] in self?.onRenameConversationTab?(item.key) }
            }
            chip.addArrangedSubview(tab)
            if let show, let open = item.showsPreview {
                let showButton = ActionButton("显示对应预览", symbol: open ? "eye" : "eye.slash") { show(item.path) }
                showButton.contentTintColor = palette.muted
                showButton.widthAnchor.constraint(equalToConstant: 21).isActive = true
                chip.addArrangedSubview(showButton)
            }
            let closeButton = ActionButton("关闭 \(item.title)", symbol: "xmark", fire: closeTab)
            closeButton.imageScaling = .scaleProportionallyDown
            closeButton.contentTintColor = palette.muted
            closeButton.widthAnchor.constraint(equalToConstant: 20).isActive = true
            chip.addArrangedSubview(closeButton)
            let menu = baseTabMenu(keys: tabs.map(\.key), position: position)
            chip.menu = menu
            for view in chip.arrangedSubviews { view.menu = menu }
            stack.addArrangedSubview(chip)
        }
    }

    private enum TabCloseRange {
        case all, others, left, right

        var title: String {
            switch self {
            case .all: "全部关闭"
            case .others: "关闭其他标签"
            case .left: "关闭左侧标签"
            case .right: "关闭右侧标签"
            }
        }
    }


    private func baseTabMenu(keys: [String], position: Int) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for (scope, members) in [(TabCloseRange.all, keys),
                                 (.others, keys.enumerated().compactMap { $0.offset == position ? nil : $0.element }),
                                 (.left, Array(keys.prefix(position))), (.right, Array(keys.dropFirst(position + 1)))] {
            let item = NSMenuItem(title: scope.title, action: #selector(closeBaseTabs(_:)), keyEquivalent: "")
            item.target = self
            item.isEnabled = !members.isEmpty
            item.representedObject = members
            menu.addItem(item)
        }
        if keys.indices.contains(position) { configureTabExport?(menu, keys[position]) }
        return menu
    }

    @objc private func closeBaseTabs(_ sender: NSMenuItem) {
        if let keys = sender.representedObject as? [String] { onCloseWorkspaceTabs?(keys) }
    }

    private func refreshRail() {
        for (item, button) in zip(SidebarMode.allCases, railButtons) {
            let selected = showsSidebar && item == mode
            button.contentTintColor = selected ? palette.accent : palette.muted
            paint(button, selected ? palette.panel : palette.sidebar)
            button.layer?.cornerRadius = 4
        }
    }

    @objc private func chooseRow() {
        guard rows.indices.contains(table.clickedRow) else {
            outlineMouseClick = nil
            return
        }
        let row = rows[table.clickedRow]
        outlineMouseClick = mode == .outline && row.group != nil ? row : nil
        if row.group != nil || mode == .files { onRow?(row) }
    }

    @objc private func openRow() {
        let firstClick = outlineMouseClick
        outlineMouseClick = nil
        guard mode != .files, mode != .search, rows.indices.contains(table.clickedRow) else { return }
        let row = rows[table.clickedRow]
        guard row.path != nil else { return }
        if mode == .outline, let firstClick, row.group == firstClick.group, row.path == firstClick.path,
           row.line == firstClick.line, row.expanded != firstClick.expanded {
            // The first click has already changed the branch. Restore it before navigation.
            onRow?(row)
        }
        navigateSidebarRow(row)
    }

    private func navigateSidebarRow(_ row: SidebarRow) {
        var target = row
        target.group = nil
        onRow?(target)
    }

    private func openKeyboardFile(at index: Int) {
        guard mode == .files, rows.indices.contains(index), rows[index].path != nil else { return }
        onRow?(rows[index])
    }

    private func handleTreeKey(_ event: NSEvent) -> Bool {
        let selected = table.selectedRow
        guard mode == .outline || mode == .files, rows.indices.contains(selected),
              event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty else { return false }
        outlineMouseClick = nil
        let row = rows[selected]
        switch event.keyCode {
        case 36, 76:
            guard mode == .outline else { return false }
            navigateSidebarRow(row)
        case 123, 124:
            let expand = event.keyCode == 124
            if row.group != nil, row.expanded != expand {
                onRow?(row)
                if table.selectedRow != selected {
                    table.selectRowIndexes(IndexSet(integer: selected), byExtendingSelection: false)
                }
            } else {
                let target: Int?
                if expand {
                    let next = selected + 1
                    target = rows.indices.contains(next) && rows[next].indent > row.indent ? next : nil
                } else {
                    target = rows[..<selected].lastIndex(where: { $0.indent < row.indent })
                }
                if let target {
                    table.selectRowIndexes(IndexSet(integer: target), byExtendingSelection: false)
                    table.scrollRowToVisible(target)
                    openKeyboardFile(at: target)
                }
            }
        default:
            return false
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        if mode != .outline, event.keyCode == 36, rows.indices.contains(table.selectedRow) {
            onRow?(rows[table.selectedRow])
        } else {
            super.keyDown(with: event)
        }
    }

    func controlTextDidChange(_ notification: Notification) {
        onSearch?(filterText)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard mode == .search, rows.indices.contains(table.selectedRow) else { return }
        let row = rows[table.selectedRow]
        table.deselectAll(nil)
        onRow?(row)
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if mode == .search { return 51.92 }
        return rows[row].subtitle == nil ? 27 : 39
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        SidebarCell(row: rows[row], color: palette.muted, isSearchResult: mode == .search)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        if navigationAction.navigationType == .other,
           navigationAction.request.url?.isFileURL == true || navigationAction.request.url?.absoluteString == "about:blank" {
            decisionHandler(.allow)
            return
        }
        decisionHandler(.cancel)
        if navigationAction.navigationType == .linkActivated,
           let url = navigationAction.request.url, let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) {
            NSWorkspace.shared.open(url)
        }
    }
}

extension WorkspaceView: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let file = menu as? ProjectFileContextMenu else { return }
        file.removeAllItems()
        populateFileMenu(file, path: file.path)
    }

    private func fileContextMenu(_ path: String) -> NSMenu {
        let menu = ProjectFileContextMenu(path: path)
        menu.delegate = self
        populateFileMenu(menu, path: path)
        return menu
    }

    private func populateFileMenu(_ menu: NSMenu, path: String) {
        menu.autoenablesItems = false
        func add(_ title: String, _ command: Selector, enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: command, keyEquivalent: "")
            item.target = self
            item.representedObject = path
            item.isEnabled = enabled
            menu.addItem(item)
        }
        let exists = FileManager.default.fileExists(atPath: path)
        if URL(fileURLWithPath: path).pathExtension.lowercased() == "tex" {
            add("作为主文件打开", #selector(openAsEntry(_:)), enabled: exists && onOpenAsEntry != nil)
        }
        if onRenameFile != nil { add("重命名", #selector(renameFile(_:)), enabled: exists && canRenameFile?() == true) }
        add(favorites.contains(path) ? "取消优先显示" : "优先显示", #selector(changePriority(_:)), enabled: exists && onPriority != nil)
    }

    @objc private func changePriority(_ sender: NSMenuItem) {
        if let path = sender.representedObject as? String { onPriority?(path, !favorites.contains(path)) }
    }

    @objc private func openAsEntry(_ sender: NSMenuItem) {
        if let path = sender.representedObject as? String { onOpenAsEntry?(path) }
    }

    @objc private func renameFile(_ sender: NSMenuItem) {
        if let path = sender.representedObject as? String { onRenameFile?(path) }
    }
}

extension NSPasteboard.PasteboardType {
    static let texeedProjectFile = Self("org.texeed.project-file")
}

@MainActor private final class PriorityDropZone: NSView {
    var acceptPath: ((String) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.texeedProjectFile, .fileURL])
    }

    required init?(coder: NSCoder) { nil }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggedPaths(sender).isEmpty ? [] : .link
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let paths = draggedPaths(sender)
        for path in paths { acceptPath?(path) }
        return !paths.isEmpty
    }

    private func draggedPaths(_ sender: NSDraggingInfo) -> [String] {
        if let local = sender.draggingPasteboard.string(forType: .texeedProjectFile) { return [local] }
        let files = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]
        return files?.map(\.path) ?? []
    }
}

@MainActor func paint(_ view: NSView, _ color: NSColor) {
    view.wantsLayer = true
    view.layer?.backgroundColor = color.cgColor
}

@MainActor func addPinned(_ child: NSView, to parent: NSView) {
    child.translatesAutoresizingMaskIntoConstraints = false
    parent.addSubview(child)
    NSLayoutConstraint.activate([
        child.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
        child.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
        child.topAnchor.constraint(equalTo: parent.topAnchor),
        child.bottomAnchor.constraint(equalTo: parent.bottomAnchor)
    ])
}

extension NSLayoutConstraint {
    @MainActor func priorityActivate(_ priority: NSLayoutConstraint.Priority) {
        self.priority = priority
        isActive = true
    }
}
