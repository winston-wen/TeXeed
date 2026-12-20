import AppKit
import Carbon.HIToolbox

/// A view whose feature-specific menu takes precedence over the plain text menu.
protocol TeXeedContextMenuProvider: AnyObject {}

/// The window dispatches the gesture for a feature that owns more than one kind of hit target.
@MainActor protocol TeXeedWindowContextMenu: TeXeedContextMenuProvider {
    func prepareWindowContextMenu(for event: NSEvent)
    func windowContextMenu(at point: NSPoint) -> NSMenu?
}

extension TeXeedWindowContextMenu {
    func prepareWindowContextMenu(for event: NSEvent) {}
}

/// A feature whose pointer menu owns its popup and must see the actual press
/// and release event types before AppKit translates Control-click.
@MainActor protocol TeXeedPointerContextMenu: TeXeedContextMenuProvider {
    var ownsPointerContextMenu: Bool { get }
    func preparePointerContextMenu(_ event: NSEvent)
    func presentPointerContextMenu(_ event: NSEvent)
}

/// A workspace tab whose menu uses the grid and the tab under the pointer.
@MainActor protocol TeXeedWorkspaceTabContext: AnyObject {
    var workspaceTabKey: String? { get }
}

@MainActor protocol TeXeedWorkspaceResizeCapture: AnyObject {
    var capturesWorkspaceResize: Bool { get }
}

@MainActor protocol TeXeedFocusBoundary: AnyObject {
    func keyboardFocusWithinChanged(_ focused: Bool)
}

@MainActor
enum TeXeedTextContextMenu {
    static func matchesKeyboardShortcut(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.control, .shift, .command, .option])
        return (event.keyCode == kVK_ContextualMenu && modifiers.isEmpty) ||
            (event.keyCode == kVK_F10 && modifiers == .shift)
    }

    static func editing(_ editor: NSTextView, menu supplied: NSMenu? = nil, showsAccessKeys: Bool = false) -> NSMenu {
        let secure = editor.delegate is NSSecureTextField
        let menu = supplied ?? NSMenu()
        menu.autoenablesItems = false
        for (title, action, key, accessKey) in [("剪切", #selector(NSText.cut(_:)), "x", "T"),
                                               ("复制", #selector(NSText.copy(_:)), "c", "C"),
                                               ("粘贴", #selector(NSText.paste(_:)), "v", "P")] {
            let item = NSMenuItem(title: showsAccessKeys ? title + "(" + accessKey + ")" : title,
                                  action: action, keyEquivalent: key)
            item.target = editor
            item.isEnabled = (!secure || key == "v") && editor.validateUserInterfaceItem(item)
            menu.addItem(item)
        }
        return menu
    }

    static func atPointer(_ windowPoint: NSPoint, in editor: NSTextView) -> NSMenu? {
        guard prepareSelection(at: windowPoint, in: editor) else { return nil }
        return editing(editor)
    }

    static func prepareSelection(at windowPoint: NSPoint, in editor: NSTextView) -> Bool {
        guard let window = editor.window else { return false }
        if editor.hasMarkedText() { editor.unmarkText() }
        let point = editor.convert(windowPoint, from: nil)
        let index = editor.characterIndexForInsertion(at: point)
        let screenPoint = window.convertPoint(toScreen: windowPoint)
        let insideSelection = editor.selectedRanges.contains { selection in
            [index, index - 1].contains { character in
                guard character >= 0, NSLocationInRange(character, selection.rangeValue) else { return false }
                return editor.firstRect(forCharacterRange: NSRange(location: character, length: 1), actualRange: nil)
                    .contains(screenPoint)
            }
        }
        guard editor.isEditable || insideSelection else { return false }
        if !insideSelection, index >= 0, index <= (editor.string as NSString).length {
            editor.setSelectedRange(NSRange(location: index, length: 0))
        }
        return true
    }
}

/// Context menus for plain text controls in TeXeed-owned windows. Feature views
/// with their own menu handlers and system open/save panels keep their own routing.
@MainActor
class TeXeedWindow: NSWindow {
    private let textContext = TeXeedTextContextRouter()
    private var readingDrag: ReadingDragGesture?
    private var captionMenu: CaptionWindowMenu?
    private struct FullscreenTransition {
        let entering: Bool
        let requestedPlacement: ProjectWindowPlacement?
    }
    private var fullscreenTransition: FullscreenTransition?
    private var fullscreenPlacement: ProjectWindowPlacement?
    private var pendingPlacement: ProjectWindowPlacement?
    private var pendingFullscreenLayout = false
    private var placementRevision = 0
    private var layingOutForFullscreen = false
    var canRestoreProjectPlacement: (() -> Bool)?
    var editProjectTitle: ((NSPoint) -> Bool)?
    var onPrimaryPointer: ((NSPoint) -> Void)?
    var onSecondaryPointer: (() -> Void)?
    var onTabGridPress: ((String) -> Void)?
    var onTabMenuOpening: (() -> Void)?
    var onCancelPointerGesture: (() -> Bool)?
    var onKeyDown: ((NSEvent) -> Bool)?
    var onSwitchWorkspaceTab: ((Int, Bool) -> Bool)?
    var canSwipeWorkspaceTabs: (() -> Bool)?
    private var workspaceSwipe = WorkspaceThreeFingerSwipe()
    private var suppressSwipeMomentum = false

    override init(contentRect: NSRect, styleMask style: NSWindow.StyleMask, backing backingStoreType: NSWindow.BackingStoreType,
                  defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: style, backing: backingStoreType, defer: flag)
        // The shared Windows theme composes translucent brushes in sRGB.
        colorSpace = .sRGB
    }

    private func focusBoundary(for responder: NSResponder?) -> (any TeXeedFocusBoundary)? {
        var view = responder as? NSView
        if let editor = responder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSView {
            view = field
        }
        while let current = view {
            if let focus = current as? any TeXeedFocusBoundary { return focus }
            view = current.superview
        }
        return nil
    }

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        guard isKeyWindow else { return super.makeFirstResponder(responder) }
        let previous = focusBoundary(for: firstResponder)
        let accepted = super.makeFirstResponder(responder)
        let current = focusBoundary(for: firstResponder)
        if previous !== current {
            previous?.keyboardFocusWithinChanged(false)
            current?.keyboardFocusWithinChanged(true)
        }
        return accepted
    }

    override func becomeKey() {
        super.becomeKey()
        focusBoundary(for: firstResponder)?.keyboardFocusWithinChanged(true)
    }

    override func resignKey() {
        cancelReadingDrag()
        workspaceSwipe = .init()
        suppressSwipeMomentum = false
        let previous = focusBoundary(for: firstResponder)
        super.resignKey()
        previous?.keyboardFocusWithinChanged(false)
    }

    func enableCaptionMenu(maximized: Bool, captionHeight: CGFloat? = nil, maximizedFrame: ((NSScreen) -> NSRect)? = nil,
                           onMaximizedChange: @escaping (Bool) -> Void) {
        captionMenu = CaptionWindowMenu(window: self, wasMaximized: maximized, captionHeight: captionHeight,
                                       maximizedFrame: maximizedFrame, onMaximizedChange: onMaximizedChange)
    }

    func showCaptionMenu(at point: NSPoint, in view: NSView) { captionMenu?.showMenu(at: point, in: view) }

    var projectWindowPlacement: ProjectWindowPlacement {
        if let pendingPlacement { return pendingPlacement }
        if let fullscreenPlacement, fullscreenTransition?.entering != false { return fullscreenPlacement }
        if let fullscreenPlacement {
            return ProjectWindowPlacement(frame: fullscreenPlacement.frame, maximized: fullscreenPlacement.maximized)
        }
        return ordinaryPlacement
    }

    private var ordinaryPlacement: ProjectWindowPlacement {
        let ordinaryFrame = captionMenu?.ordinaryFrame
        return ProjectWindowPlacement(frame: ordinaryFrame ?? frame, maximized: ordinaryFrame != nil && !isMiniaturized)
    }

    func restoreProjectWindowPlacement(_ placement: ProjectWindowPlacement, waitsForLayout: Bool = false) {
        placementRevision &+= 1
        pendingFullscreenLayout = placement.fullscreen && waitsForLayout
        let fitted = placement.fittedFrame(screens: NSScreen.screens.map(\.frame), minimum: minSize)
        if !placement.fullscreen, fullscreenTransition == nil, fullscreenPlacement == nil {
            pendingPlacement = nil
            applyOrdinaryPlacement(frame: fitted, maximized: placement.maximized)
            return
        }
        pendingPlacement = ProjectWindowPlacement(frame: fitted ?? projectWindowPlacement.frame,
                                                  maximized: placement.maximized, fullscreen: placement.fullscreen)
        advanceProjectPlacement()
    }

    func completeProjectFullscreenLayout() {
        guard pendingFullscreenLayout else { return }
        pendingFullscreenLayout = false
        resumeProjectFullscreenRestore()
    }

    func resumeProjectFullscreenRestore() {
        guard pendingPlacement != nil else { return }
        // AppKit may still be finishing a Space animation inside the delegate callback.
        DispatchQueue.main.async { [weak self] in self?.advanceProjectPlacement() }
    }

    func discardPendingProjectPlacement() {
        placementRevision &+= 1
        pendingPlacement = nil
        pendingFullscreenLayout = false
        if let fullscreenTransition {
            self.fullscreenTransition = FullscreenTransition(entering: fullscreenTransition.entering, requestedPlacement: nil)
        }
    }

    func windowWillChangeFullscreen(entering: Bool) {
        if fullscreenTransition == nil {
            // The platform's green button or the application's menu started the transition.
            discardPendingProjectPlacement()
            fullscreenTransition = FullscreenTransition(entering: entering, requestedPlacement: nil)
        }
        if entering, fullscreenPlacement == nil { captureOrdinaryPlacement() }
    }

    func windowDidChangeFullscreen(entered: Bool) {
        if !entered { leaveFullscreenPlacement() }
        fullscreenTransition = nil
        resumeProjectFullscreenRestore()
    }

    func windowFailedToChangeFullscreen(entering: Bool) {
        let failedPlacement = fullscreenTransition?.requestedPlacement
        if entering { leaveFullscreenPlacement() }
        fullscreenTransition = nil
        if let pendingPlacement, pendingPlacement != failedPlacement {
            resumeProjectFullscreenRestore()
        } else if entering {
            // Give the window another chance on activation without spinning on a failed request.
            pendingPlacement = failedPlacement
        }
    }

    var canRequestNativeFullscreen: Bool {
        NSApp.isActive && isKeyWindow && isVisible && attachedSheet == nil
    }

    func requestNativeFullscreen() { toggleFullScreen(nil) }

    private func advanceProjectPlacement() {
        guard fullscreenTransition == nil, !layingOutForFullscreen, canRestoreProjectPlacement?() != false,
              let placement = pendingPlacement else { return }
        if fullscreenPlacement != nil {
            guard canRequestNativeFullscreen else { return }
            fullscreenTransition = FullscreenTransition(entering: false, requestedPlacement: placement)
            requestNativeFullscreen()
            return
        }
        let revision = placementRevision
        applyOrdinaryPlacement(placement)
        guard placementRevision == revision else { return }
        guard placement.fullscreen else { pendingPlacement = nil; return }
        guard !pendingFullscreenLayout, canRequestNativeFullscreen else { return }
        // Use the restored project's view hierarchy at its restored frame.
        layingOutForFullscreen = true
        contentView?.layoutSubtreeIfNeeded()
        layingOutForFullscreen = false
        guard placementRevision == revision, fullscreenTransition == nil,
              canRestoreProjectPlacement?() != false, canRequestNativeFullscreen else { return }
        pendingPlacement = nil
        captureOrdinaryPlacement()
        fullscreenTransition = FullscreenTransition(entering: true, requestedPlacement: fullscreenPlacement)
        requestNativeFullscreen()
    }

    private func captureOrdinaryPlacement() {
        let placement = ordinaryPlacement
        fullscreenPlacement = ProjectWindowPlacement(frame: placement.frame, maximized: placement.maximized, fullscreen: true)
    }

    private func leaveFullscreenPlacement() {
        let placement = fullscreenPlacement
        fullscreenPlacement = nil
        if pendingPlacement == nil, let placement { applyOrdinaryPlacement(placement) }
    }

    private func applyOrdinaryPlacement(_ placement: ProjectWindowPlacement) {
        let fitted = placement.fittedFrame(screens: NSScreen.screens.map(\.frame), minimum: minSize)
        applyOrdinaryPlacement(frame: fitted, maximized: placement.maximized)
    }

    private func applyOrdinaryPlacement(frame: NSRect?, maximized: Bool) {
        if isMiniaturized { deminiaturize(nil) }
        captionMenu?.restorePlacement(frame: frame, maximized: maximized)
    }

    func cancelCaptionAdjustment() { captionMenu?.cancelAdjustment() }

    override func zoom(_ sender: Any?) {
        if captionMenu?.toggleMaximized() != true { super.zoom(sender) }
    }

    private func trackWorkspaceSwipe(_ event: NSEvent) {
        guard isKeyWindow, attachedSheet == nil, NSApp.modalWindow == nil,
              canSwipeWorkspaceTabs?() == true else { workspaceSwipe = .init(); return }
        let touches = event.touches(matching: .any, in: nil).filter { $0.type == .indirect && !$0.isResting }
        guard !touches.isEmpty else { return }
        if touches.contains(where: { $0.phase.contains(.cancelled) }) {
            _ = workspaceSwipe.update([], cancelled: true)
            return
        }
        let contacts = touches.compactMap { touch -> WorkspaceThreeFingerSwipe.Contact? in
            guard !touch.phase.contains(.ended), let id = touch.identity as? AnyHashable else { return nil }
            let size = touch.deviceSize
            let ratio = size.width > 0 && size.height > 0 ? size.height / size.width : 0.65
            return .init(id: id, position: CGPoint(x: touch.normalizedPosition.x, y: touch.normalizedPosition.y * ratio))
        }
        dispatchWorkspaceContacts(contacts)
    }

    func dispatchWorkspaceContacts(_ contacts: [WorkspaceThreeFingerSwipe.Contact], cancelled: Bool = false) {
        if let step = workspaceSwipe.update(contacts, cancelled: cancelled) { _ = onSwitchWorkspaceTab?(step, false) }
    }

    private func suppressWorkspaceSwipeScroll(_ event: NSEvent) -> Bool {
        guard event.hasPreciseScrollingDeltas else { return false }
        let horizontal = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        if event.momentumPhase.isEmpty {
            if event.phase.contains(.began) || event.phase.contains(.mayBegin) { suppressSwipeMomentum = false }
            if workspaceSwipe.ownsScroll && horizontal { suppressSwipeMomentum = true; return true }
        } else if suppressSwipeMomentum {
            if event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) { suppressSwipeMomentum = false }
            return horizontal
        }
        return false
    }

    func awaitingReadingChord(on surface: any ReadingDragSurface) -> Bool {
        readingDrag?.tracksNativeLeftPress == true && readingDrag?.belongs(to: surface) == true
    }

    var readingDragOwnsRelease: Bool { readingDrag?.ownsRelease == true }
    func finishReadingDragTracking() { readingDrag?.nativeLeftPressFinished() }

    func cancelReadingDrag(for surface: (any ReadingDragSurface)? = nil) {
        guard let readingDrag, surface == nil || surface.map({ readingDrag.belongs(to: $0) }) == true else { return }
        readingDrag.cancel(in: self)
        self.readingDrag = nil
    }

    override func nextEvent(matching mask: NSEvent.EventTypeMask, until expiration: Date?, inMode mode: RunLoop.Mode,
                            dequeue: Bool) -> NSEvent? {
        // NSTextView and AppKit buttons can track left releases without using
        // sendEvent. During that press also listen for a right button joining.
        guard mode == .eventTracking, dequeue, mask.contains(.leftMouseUp),
              let gesture = readingDrag, gesture.tracksNativeLeftPress else {
            return super.nextEvent(matching: mask, until: expiration, inMode: mode, dequeue: dequeue)
        }
        let event = super.nextEvent(matching: mask.union(.rightMouseDown), until: expiration, inMode: mode, dequeue: true)
        guard let event else { return nil }
        if event.type == .rightMouseDown {
            if event.window === self, gesture.handle(event, in: self, cancelContext: textContext.cancelPress),
               let release = gesture.interruptNativeLeftPress(with: event) { return release }
            if !mask.contains(.rightMouseDown) {
                postEvent(event, atStart: true)
                return super.nextEvent(matching: mask, until: expiration, inMode: mode, dequeue: dequeue)
            }
        } else if event.type == .leftMouseUp {
            _ = gesture.handle(event, in: self, cancelContext: textContext.cancelPress)
            if gesture.ended { readingDrag = nil }
        }
        return event
    }

    // PDFKit's local pointer monitor handles clicks before sendEvent, including
    // the right press that can turn a pending click into a pan.
    func handleReadingDrag(_ event: NSEvent, only surface: (any ReadingDragSurface)? = nil) -> Bool {
        if let readingDrag {
            if let surface, !readingDrag.belongs(to: surface) { return false }
            let consumed = readingDrag.handle(event, in: self, cancelContext: textContext.cancelPress)
            if readingDrag.ended { self.readingDrag = nil }
            if consumed { return true }
        }
        if readingDrag == nil, event.type == .leftMouseDown || event.type == .rightMouseDown {
            readingDrag = ReadingDragGesture(press: event, window: self, only: surface)
        }
        return false
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, event.clickCount == 2, !event.modifierFlags.contains(.control),
           event.locationInWindow.y >= contentLayoutRect.maxY, editProjectTitle?(event.locationInWindow) == true { return }
        if handleReadingDrag(event) { return }
        defer { if event.type == .leftMouseDown { finishReadingDragTracking() } }
        if event.type == .scrollWheel {
            if (firstResponder as? TeXeedWorkspaceResizeCapture)?.capturesWorkspaceResize == true || suppressWorkspaceSwipeScroll(event) { return }
        }
        if captionMenu?.handle(event) == true { return }
        if event.type == .gesture, canSwipeWorkspaceTabs != nil { trackWorkspaceSwipe(event) }
        if event.type == .keyDown {
            if event.keyCode == 48, attachedSheet == nil, NSApp.modalWindow == nil {
                let flags = event.modifierFlags.intersection([.control, .shift, .option, .command, .function])
                if (flags == .control || flags == [.control, .shift]), let switchTab = onSwitchWorkspaceTab {
                    if event.isARepeat || switchTab(flags.contains(.shift) ? -1 : 1, true) { return }
                }
                if flags.isEmpty || flags == .shift,
                   let practice = focusBoundary(for: firstResponder) as? AIPracticeControl,
                   practice.traverseTab(backward: flags == .shift) { return }
                if flags.isEmpty || flags == .shift,
                   AIWorkspaceView.focused(in: self)?.moveConversationFocus(reverse: flags == .shift) == true { return }
            }
            if event.keyCode == 123 || event.keyCode == 124,
               event.modifierFlags.intersection([.control, .shift, .option, .command]).isEmpty,
               let practice = focusBoundary(for: firstResponder) as? AIPracticeControl,
               practice.traverseHorizontally(event.keyCode == 123 ? -1 : 1) { return }
            if event.keyCode == 48 {
                var target = firstResponder as? NSView
                if let editor = target as? NSTextView, editor.isFieldEditor { target = editor.delegate as? NSView }
                while let view = target {
                    if let history = view as? AIHistoryView {
                        if history.handleNavigation(event) { return }
                        break
                    }
                    if let workspace = view as? WorkspaceView, let source = firstResponder as? NSView,
                       event.modifierFlags.intersection([.control, .shift, .command, .option]).isEmpty,
                       workspace.advanceHistoryFocus(from: source) { return }
                    target = view.superview
                }
            }
            if onKeyDown?(event) == true { return }
            if event.modifierFlags.intersection([.control, .shift, .option, .command]) == .control,
               event.charactersIgnoringModifiers?.lowercased() == "f",
               attachedSheet == nil, NSApp.modalWindow == nil,
               (firstResponder as? NSTextView)?.hasMarkedText() != true,
               let pane = AIWorkspaceView.focused(in: self) {
                pane.showSearch()
                return
            }
            if event.keyCode == 53, onCancelPointerGesture?() == true { return }
            if event.keyCode == 53, attachedSheet == nil, NSApp.modalWindow == nil,
               AIWorkspaceView.focused(in: self)?.closeSearchIfVisible() == true { return }
        }
        if event.type == .leftMouseDown, !event.modifierFlags.contains(.control) {
            onPrimaryPointer?(event.locationInWindow)
        } else if event.type == .rightMouseDown || event.type == .leftMouseDown || event.type == .otherMouseDown {
            onSecondaryPointer?()
        }
        if !textContext.handle(event, in: self) { super.sendEvent(event) }
    }
}

extension NSAlert {
    /// Keep TeXeed's accessory fields consistent with the main window in an AppKit-hosted sheet.
    @MainActor func beginTeXeedSheetModal(for parent: NSWindow,
                                        completionHandler: ((NSApplication.ModalResponse) -> Void)? = nil) {
        let sheet = window
        let router = TeXeedTextContextRouter()
        let monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .rightMouseUp, .leftMouseDown,
                                                                .leftMouseUp, .leftMouseDragged]) { [weak sheet] event in
            guard let sheet, router.handle(event, in: sheet) else { return event }
            return nil
        }
        beginSheetModal(for: parent) { response in
            if let monitor { NSEvent.removeMonitor(monitor) }
            completionHandler?(response)
        }
    }
}

@MainActor
private final class TeXeedTextContextRouter {
    @MainActor private enum TextContext {
        case feature(NSView & TeXeedWindowContextMenu)
        case pointer(NSView & TeXeedPointerContextMenu)
        case tableRail(AIReadingTable)
        case workspaceTab(NSView & TeXeedWorkspaceTabContext)
        case editor(NSTextView)
        case field(NSTextField)
        case passive

        func menu(at point: NSPoint, in window: NSWindow) -> NSMenu? {
            switch self {
            case let .feature(view):
                guard view.window === window, !view.isHiddenOrHasHiddenAncestor else { return nil }
                return view.windowContextMenu(at: point)
            case let .workspaceTab(tab):
                guard tab.window === window, !tab.isHiddenOrHasHiddenAncestor else { return nil }
                return tab.menu
            case let .editor(editor):
                guard editor.window === window, !editor.isHiddenOrHasHiddenAncestor else { return nil }
                return TeXeedTextContextMenu.atPointer(point, in: editor)
            case let .field(field):
                guard field.window === window, !field.isHiddenOrHasHiddenAncestor else { return nil }
                if field.currentEditor() == nil { window.makeFirstResponder(field) }
                guard let editor = field.currentEditor() as? NSTextView else { return nil }
                return TeXeedTextContextMenu.atPointer(point, in: editor)
            case .passive, .pointer, .tableRail:
                return nil
            }
        }

        var readingTable: Bool {
            switch self {
            case .tableRail: true
            case .pointer(let view): (view as? AIReadingTextView)?.isAnswerTableReader == true
            default: false
            }
        }
    }

    private var textContextPress: (type: NSEvent.EventType, location: NSPoint, target: TextContext)?

    func cancelPress() { textContextPress = nil }

    func handle(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard event.window === window else { return false }
        switch event.type {
        case .rightMouseDown, .leftMouseDown:
            textContextPress = nil
            guard event.type == .rightMouseDown || event.modifierFlags.contains(.control),
                  let target = textContext(at: event.locationInWindow, in: window) else { return false }
            switch target {
            case let .feature(view):
                view.prepareWindowContextMenu(for: event)
            case let .pointer(view):
                if event.type == .leftMouseDown,
                   event.modifierFlags.intersection([.control, .shift, .command, .option]) != .control { return false }
                view.preparePointerContextMenu(event)
            case let .tableRail(table):
                table.prepareRailContextMenu(event)
            case let .workspaceTab(tab):
                if let key = tab.workspaceTabKey { (window as? TeXeedWindow)?.onTabGridPress?(key) }
            default:
                break
            }
            textContextPress = (event.type, event.locationInWindow, target)
            return true
        case .leftMouseDragged:
            return textContextPress?.type == .leftMouseDown
        case .rightMouseUp, .leftMouseUp:
            let downType: NSEvent.EventType = event.type == .rightMouseUp ? .rightMouseDown : .leftMouseDown
            guard let press = textContextPress, press.type == downType else { return false }
            textContextPress = nil
            if press.target.readingTable {
                presentTableContextMenu(from: press.target, pressedAt: press.location, event: event, in: window)
                return true
            }
            if case let .pointer(view) = press.target {
                if view.window === window, !view.isHiddenOrHasHiddenAncestor { view.presentPointerContextMenu(event) }
                return true
            }
            var point = press.location
            if case let .workspaceTab(tab) = press.target {
                point = event.locationInWindow
                guard let view = hitView(at: point, in: window), view === tab || view.isDescendant(of: tab) else { return true }
            }
            if let contentView = window.contentView, let menu = press.target.menu(at: point, in: window) {
                if case .workspaceTab = press.target { (window as? TeXeedWindow)?.onTabMenuOpening?() }
                menu.popUp(positioning: nil, at: contentView.convert(point, from: nil), in: contentView)
            }
            return true
        default:
            return false
        }
    }

    private func presentTableContextMenu(from source: TextContext, pressedAt: NSPoint, event: NSEvent, in window: NSWindow) {
        let point = event.locationInWindow
        let origin: AIReadingTextView?
        if case let .pointer(view) = source { origin = view as? AIReadingTextView }
        else { origin = nil }
        let destination = textContext(at: point, in: window)
        if case let .pointer(view) = destination, view === origin {
            view.presentPointerContextMenu(event)
            return
        }
        origin?.interruptReadingPointerGesture()
        if case let .tableRail(table) = destination {
            if case let .tableRail(original) = source, original === table {
                table.presentRailContextMenu(event, pressedAt: pressedAt)
            } else {
                table.presentRailContextMenu(event)
            }
        } else if case let .pointer(view) = destination, let reader = view as? AIReadingTextView {
            reader.presentReleasedTableContextMenu(event)
        } else if let composer = hitView(at: point, in: window) as? AIComposer,
                  let workspace = composer.delegate as? AIWorkspaceView {
            let menu = TeXeedTextContextMenu.editing(composer, menu: AIReadingCommandMenu(.editor))
            _ = workspace.showReadingMenu(menu, at: composer.convert(point, from: nil), in: composer, defersFocus: true)
        } else if let content = window.contentView, let menu = destination?.menu(at: point, in: window) {
            menu.popUp(positioning: nil, at: content.convert(point, from: nil), in: content)
        }
    }

    private func hitView(at location: NSPoint, in window: NSWindow) -> NSView? {
        guard let contentView = window.contentView else { return nil }
        let point = contentView.superview?.convert(location, from: nil) ?? location
        return contentView.hitTest(point)
    }

    private func textContext(at location: NSPoint, in window: NSWindow) -> TextContext? {
        guard let hit = hitView(at: location, in: window) else { return nil }
        var ancestor: NSView? = hit
        while let view = ancestor {
            if let rail = view as? AIReadingScrollbar, let table = rail.superview as? AIReadingTable,
               table.horizontalScroller === rail { return .tableRail(table) }
            if let pointer = view as? (NSView & TeXeedPointerContextMenu), pointer.ownsPointerContextMenu { return .pointer(pointer) }
            if let feature = view as? (NSView & TeXeedWindowContextMenu) { return .feature(feature) }
            if let tab = (view as? (NSView & TeXeedWorkspaceTabContext))
                ?? (view.superview as? (NSView & TeXeedWorkspaceTabContext)), tab.menu != nil {
                return .workspaceTab(tab)
            }
            if view is TeXeedContextMenuProvider { return nil }
            if let menu = view.menu, menu !== type(of: view).defaultMenu { return nil }
            ancestor = view.superview
        }
        if let editor = hit as? NSTextView {
            guard editor.isFieldEditor || type(of: editor) == NSTextView.self else { return nil }
            return editor.isSelectable ? .editor(editor) : .passive
        }
        if let field = hit as? NSTextField {
            if field.isEditable && field.isEnabled { return .field(field) }
            if field.isSelectable { return .passive }
        }
        return nil
    }
}
