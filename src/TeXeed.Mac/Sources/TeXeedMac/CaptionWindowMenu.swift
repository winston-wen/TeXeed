import AppKit

@MainActor
final class CaptionWindowMenu: NSObject {
    private enum Command: Int, CaseIterable {
        case restore, move, resize, minimize, maximize, close

        var title: String {
            switch self {
            case .restore: "还原"
            case .move: "移动"
            case .resize: "大小"
            case .minimize: "最小化"
            case .maximize: "最大化"
            case .close: "关闭"
            }
        }
    }

    private struct MaximizedWindow {
        let normalFrame: NSRect
        let autosaveName: String
    }

    private struct Adjustment {
        let command: Command
        let observedMouseMoves: Bool
        var frame: NSRect
        var pointer: NSPoint
        var horizontalEdge: NSRectEdge?
        var verticalEdge: NSRectEdge?

        mutating func chooseResizeEdges(for delta: NSPoint) -> Bool {
            if delta.x != 0, horizontalEdge == nil {
                horizontalEdge = delta.x < 0 ? .minX : .maxX
                return true
            }
            if delta.y != 0, verticalEdge == nil {
                verticalEdge = delta.y < 0 ? .minY : .maxY
                return true
            }
            return false
        }
    }

    private weak var window: NSWindow?
    private let onMaximizedChange: (Bool) -> Void
    private let captionHeight: CGFloat?
    private let maximizedFrame: ((NSScreen) -> NSRect)?
    private var maximized: MaximizedWindow?
    private var captionPress: NSEvent.EventType?
    private var adjustment: Adjustment?
    private var outline: NSPanel?

    init(window: NSWindow, wasMaximized: Bool, captionHeight: CGFloat? = nil,
         maximizedFrame: ((NSScreen) -> NSRect)? = nil, onMaximizedChange: @escaping (Bool) -> Void) {
        self.window = window
        self.captionHeight = captionHeight
        self.maximizedFrame = maximizedFrame
        self.onMaximizedChange = onMaximizedChange
        super.init()
        if wasMaximized { maximize() }
    }

    func handle(_ event: NSEvent) -> Bool {
        guard let window, event.window === window else { return false }
        if adjustment != nil, handleAdjustment(event, in: window) { return true }
        switch event.type {
        case .rightMouseDown, .leftMouseDown:
            captionPress = nil
            guard event.type == .rightMouseDown || event.modifierFlags.contains(.control),
                  inCaption(event.locationInWindow, window: window) else { return false }
            captionPress = event.type
            return true
        case .leftMouseDragged:
            return captionPress == .leftMouseDown
        case .rightMouseUp, .leftMouseUp:
            let down: NSEvent.EventType = event.type == .rightMouseUp ? .rightMouseDown : .leftMouseDown
            guard captionPress == down else { return false }
            captionPress = nil
            if let content = window.contentView, inCaption(event.locationInWindow, window: window) {
                let point = content.convert(event.locationInWindow, from: nil)
                showMenu(at: point, in: content)
            }
            return true
        default:
            return false
        }
    }

    var ordinaryFrame: NSRect? { maximized?.normalFrame }

    func restorePlacement(frame: NSRect?, maximized targetMaximized: Bool) {
        guard let window else { return }
        let currentFrame = maximized?.normalFrame ?? window.frame
        let newFrame = frame.flatMap { ProjectWindowPlacement.matches($0, currentFrame) ? nil : $0 }
        if maximized != nil, newFrame != nil || !targetMaximized {
            restore(frame: newFrame)
        } else if let newFrame {
            window.setFrame(newFrame, display: true)
        }
        if targetMaximized { maximize() }
    }

    func toggleMaximized() -> Bool {
        guard let window, !window.styleMask.contains(.fullScreen) else { return false }
        if maximized == nil { maximize() }
        else { restore() }
        return true
    }

    func cancelAdjustment() {
        captionPress = nil
        endAdjustment(commit: false)
    }

    private func inCaption(_ point: NSPoint, window: NSWindow) -> Bool {
        let captionBottom = captionHeight.map { window.frame.height - $0 } ?? window.contentLayoutRect.maxY
        return !window.styleMask.contains(.fullScreen) && point.x >= 0 && point.x < window.frame.width
            && point.y >= captionBottom && point.y < window.frame.height
    }

    func showMenu(at point: NSPoint, in view: NSView) {
        guard let window else { return }
        makeMenu(window).popUp(positioning: nil, at: point, in: view)
    }

    private func makeMenu(_ window: NSWindow) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let fullSize = maximized != nil
        for command in Command.allCases {
            if command == .close { menu.addItem(.separator()) }
            let item = NSMenuItem(title: command.title, action: #selector(runCommand(_:)), keyEquivalent: "")
            item.target = self
            item.tag = command.rawValue
            switch command {
            case .restore: item.isEnabled = fullSize || window.isMiniaturized
            case .move: item.isEnabled = !fullSize && window.isMovable
            case .resize, .maximize: item.isEnabled = !fullSize && window.styleMask.contains(.resizable)
            case .minimize: item.isEnabled = window.styleMask.contains(.miniaturizable)
            case .close: item.isEnabled = window.styleMask.contains(.closable)
            }
            menu.addItem(item)
        }
        return menu
    }

    @objc private func runCommand(_ item: NSMenuItem) {
        guard let command = Command(rawValue: item.tag), let window else { return }
        switch command {
        case .restore:
            if window.isMiniaturized { window.deminiaturize(nil) }
            else { restore() }
        case .move, .resize:
            startAdjustment(command, in: window)
        case .minimize: window.performMiniaturize(nil)
        case .maximize: maximize()
        case .close: window.performClose(nil)
        }
    }

    private func maximize() {
        guard maximized == nil, let window, let screen = window.screen ?? NSScreen.main else { return }
        let normal = MaximizedWindow(normalFrame: window.frame, autosaveName: window.frameAutosaveName)
        // Keep AppKit's saved frame pointing to the ordinary window while maximized.
        if !normal.autosaveName.isEmpty {
            window.saveFrame(usingName: normal.autosaveName)
            window.setFrameAutosaveName("")
        }
        maximized = normal
        window.setFrame(maximizedFrame?(screen) ?? screen.visibleFrame, display: true)
        onMaximizedChange(true)
    }

    private func restore(frame: NSRect? = nil) {
        guard let window, let normal = maximized else { return }
        maximized = nil
        window.setFrame(frame ?? normal.normalFrame, display: true)
        if !normal.autosaveName.isEmpty {
            window.saveFrame(usingName: normal.autosaveName)
            window.setFrameAutosaveName(normal.autosaveName)
        }
        onMaximizedChange(false)
    }

    private func startAdjustment(_ command: Command, in window: NSWindow) {
        if adjustment != nil { endAdjustment(commit: false) }
        adjustment = Adjustment(command: command, observedMouseMoves: window.acceptsMouseMovedEvents,
                                frame: window.frame, pointer: NSEvent.mouseLocation)
        window.acceptsMouseMovedEvents = true
        let panel = NSPanel(contentRect: window.frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = true
        panel.isReleasedWhenClosed = false
        panel.contentView?.setAccessibilityIdentifier("TeXeed.CaptionAdjustment")
        panel.contentView?.wantsLayer = true
        panel.contentView?.layer?.borderWidth = 1
        panel.contentView?.layer?.borderColor = NSColor.controlAccentColor.cgColor
        outline = panel
        panel.order(.above, relativeTo: window.windowNumber)
    }

    private func handleAdjustment(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard var adjustment else { return false }
        var delta: NSPoint
        switch event.type {
        case .keyDown:
            switch event.keyCode {
            case 53:
                endAdjustment(commit: false)
                return true
            case 36, 76:
                endAdjustment(commit: true)
                return true
            case 123: delta = NSPoint(x: -1, y: 0)
            case 124: delta = NSPoint(x: 1, y: 0)
            case 125: delta = NSPoint(x: 0, y: -1)
            case 126: delta = NSPoint(x: 0, y: 1)
            default: return true
            }
            if adjustment.command == .resize, adjustment.chooseResizeEdges(for: delta) {
                self.adjustment = adjustment
                return true
            }
            delta.x *= 11
            delta.y *= 11
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged:
            let point = window.convertPoint(toScreen: event.locationInWindow)
            delta = NSPoint(x: point.x - adjustment.pointer.x, y: point.y - adjustment.pointer.y)
            adjustment.pointer = point
            if adjustment.command == .resize, adjustment.horizontalEdge == nil, adjustment.verticalEdge == nil {
                adjustment.horizontalEdge = .maxX
                adjustment.verticalEdge = .minY
            }
        case .leftMouseDown:
            endAdjustment(commit: true)
            return true
        case .rightMouseDown:
            endAdjustment(commit: false)
            return true
        default:
            return false
        }
        var frame = adjustment.frame
        if adjustment.command == .move {
            frame.origin.x += delta.x
            frame.origin.y += delta.y
        } else {
            if let horizontal = adjustment.horizontalEdge {
                let change = horizontal == .minX ? -delta.x : delta.x
                let width = min(max(frame.width + change, window.minSize.width), window.maxSize.width)
                if horizontal == .minX { frame.origin.x = frame.maxX - width }
                frame.size.width = width
            }
            if let vertical = adjustment.verticalEdge {
                let change = vertical == .minY ? -delta.y : delta.y
                let height = min(max(frame.height + change, window.minSize.height), window.maxSize.height)
                if vertical == .minY { frame.origin.y = frame.maxY - height }
                frame.size.height = height
            }
        }
        adjustment.frame = frame
        self.adjustment = adjustment
        outline?.setFrame(frame, display: true)
        return true
    }

    private func endAdjustment(commit: Bool) {
        guard let window, let current = adjustment else { return }
        adjustment = nil
        outline?.close()
        outline = nil
        window.acceptsMouseMovedEvents = current.observedMouseMoves
        if commit { window.setFrame(current.frame, display: true) }
    }
}
