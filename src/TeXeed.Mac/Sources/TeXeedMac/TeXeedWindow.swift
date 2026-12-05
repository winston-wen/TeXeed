import AppKit

/// A view whose feature-specific menu takes precedence over the plain text menu.
protocol TeXeedContextMenuProvider: AnyObject {}

/// The window dispatches the gesture for a feature that owns more than one kind of hit target.
@MainActor protocol TeXeedWindowContextMenu: TeXeedContextMenuProvider {
    func windowContextMenu(at point: NSPoint) -> NSMenu?
}

@MainActor
enum TeXeedTextContextMenu {
    static func editing(_ editor: NSTextView) -> NSMenu {
        let secure = editor.delegate is NSSecureTextField
        let menu = NSMenu()
        menu.autoenablesItems = false
        for (title, action, key) in [("剪切", #selector(NSText.cut(_:)), "x"),
                                    ("复制", #selector(NSText.copy(_:)), "c"),
                                    ("粘贴", #selector(NSText.paste(_:)), "v")] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = editor
            item.isEnabled = (!secure || key == "v") && editor.validateUserInterfaceItem(item)
            menu.addItem(item)
        }
        return menu
    }

    static func atPointer(_ windowPoint: NSPoint, in editor: NSTextView) -> NSMenu? {
        guard let window = editor.window else { return nil }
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
        guard editor.isEditable || insideSelection else { return nil }
        if !insideSelection, index >= 0, index <= (editor.string as NSString).length {
            editor.setSelectedRange(NSRange(location: index, length: 0))
        }
        return editing(editor)
    }
}

/// Context menus for plain text controls in TeXeed-owned windows. Feature views
/// with their own menu handlers and system open/save panels keep their own routing.
@MainActor
class TeXeedWindow: NSWindow {
    private let textContext = TeXeedTextContextRouter()
    private var captionMenu: CaptionWindowMenu?
    private var fullscreenPlacement: ProjectWindowPlacement?
    var onPrimaryPointer: ((NSPoint) -> Void)?
    var onCancelPointerGesture: (() -> Bool)?

    func enableCaptionMenu(maximized: Bool, onMaximizedChange: @escaping (Bool) -> Void) {
        captionMenu = CaptionWindowMenu(window: self, wasMaximized: maximized, onMaximizedChange: onMaximizedChange)
    }

    var projectWindowPlacement: ProjectWindowPlacement {
        if let fullscreenPlacement { return fullscreenPlacement }
        let ordinaryFrame = captionMenu?.ordinaryFrame
        return ProjectWindowPlacement(frame: ordinaryFrame ?? frame, maximized: ordinaryFrame != nil && !isMiniaturized)
    }

    func restoreProjectWindowPlacement(_ placement: ProjectWindowPlacement) {
        let screens = NSScreen.screens.map(\.frame)
        let frame = placement.fittedFrame(screens: screens, minimum: minSize)
        if let fullscreenPlacement {
            self.fullscreenPlacement = ProjectWindowPlacement(frame: frame ?? fullscreenPlacement.frame,
                                                              maximized: placement.maximized)
            return
        }
        if isMiniaturized { deminiaturize(nil) }
        captionMenu?.restorePlacement(frame: frame, maximized: placement.maximized)
    }

    func capturePlacementForFullscreen() {
        if fullscreenPlacement == nil { fullscreenPlacement = projectWindowPlacement }
    }

    func restorePlacementAfterFullscreen() {
        guard let placement = fullscreenPlacement else { return }
        fullscreenPlacement = nil
        restoreProjectWindowPlacement(placement)
    }

    func cancelCaptionAdjustment() { captionMenu?.cancelAdjustment() }

    override func zoom(_ sender: Any?) {
        if captionMenu?.toggleMaximized() != true { super.zoom(sender) }
    }

    override func sendEvent(_ event: NSEvent) {
        if captionMenu?.handle(event) == true { return }
        if event.type == .keyDown, event.keyCode == 53, onCancelPointerGesture?() == true { return }
        if event.type == .leftMouseDown, !event.modifierFlags.contains(.control) {
            onPrimaryPointer?(event.locationInWindow)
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
        case editor(NSTextView)
        case field(NSTextField)
        case passive

        func menu(at point: NSPoint, in window: NSWindow) -> NSMenu? {
            switch self {
            case let .feature(view):
                guard view.window === window, !view.isHiddenOrHasHiddenAncestor else { return nil }
                return view.windowContextMenu(at: point)
            case let .editor(editor):
                guard editor.window === window, !editor.isHiddenOrHasHiddenAncestor else { return nil }
                return TeXeedTextContextMenu.atPointer(point, in: editor)
            case let .field(field):
                guard field.window === window, !field.isHiddenOrHasHiddenAncestor else { return nil }
                if field.currentEditor() == nil { window.makeFirstResponder(field) }
                guard let editor = field.currentEditor() as? NSTextView else { return nil }
                return TeXeedTextContextMenu.atPointer(point, in: editor)
            case .passive:
                return nil
            }
        }
    }

    private var textContextPress: (type: NSEvent.EventType, location: NSPoint, target: TextContext)?

    func handle(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard event.window === window else { return false }
        switch event.type {
        case .rightMouseDown, .leftMouseDown:
            textContextPress = nil
            guard event.type == .rightMouseDown || event.modifierFlags.contains(.control),
                  let target = textContext(at: event.locationInWindow, in: window) else { return false }
            textContextPress = (event.type, event.locationInWindow, target)
            return true
        case .leftMouseDragged:
            return textContextPress?.type == .leftMouseDown
        case .rightMouseUp, .leftMouseUp:
            let downType: NSEvent.EventType = event.type == .rightMouseUp ? .rightMouseDown : .leftMouseDown
            guard let press = textContextPress, press.type == downType else { return false }
            textContextPress = nil
            if let contentView = window.contentView, let menu = press.target.menu(at: press.location, in: window) {
                menu.popUp(positioning: nil, at: contentView.convert(press.location, from: nil), in: contentView)
            }
            return true
        default:
            return false
        }
    }

    private func textContext(at location: NSPoint, in window: NSWindow) -> TextContext? {
        guard let contentView = window.contentView else { return nil }
        let point = contentView.superview?.convert(location, from: nil) ?? location
        guard let hit = contentView.hitTest(point) else { return nil }
        var ancestor: NSView? = hit
        while let view = ancestor {
            if let feature = view as? (NSView & TeXeedWindowContextMenu) { return .feature(feature) }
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
