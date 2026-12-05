import AppKit
import CoreGraphics

private struct ProbeFailure: LocalizedError { let errorDescription: String? }
private let eventIdentity: Int64 = 0x5445_5845_4544

@MainActor @main private enum SystemDrag {
    static func main() {
        let arguments = CommandLine.arguments
        let folder = URL(fileURLWithPath: arguments[2], isDirectory: true)
        do {
            switch arguments[1] {
            case "preflight":
                guard CGPreflightPostEventAccess(), CGPreflightListenEventAccess(), unlocked() else {
                    throw ProbeFailure(errorDescription: "The desktop is locked or Quartz permissions are unavailable")
                }
                guard let previous = NSWorkspace.shared.frontmostApplication else {
                    throw ProbeFailure(errorDescription: "There is no active graphical session")
                }
                try write(["pid": previous.processIdentifier, "screenCount": NSScreen.screens.count], folder, "preflight.json")
            case "source":
                try runSource(folder)
            case "drive":
                try runDriver(folder)
            default: throw ProbeFailure(errorDescription: "Unknown system drag command")
            }
        } catch {
            fputs("\(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    static func runSource(_ folder: URL) throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        guard let display = NSScreen.screens.first else { throw ProbeFailure(errorDescription: "Missing main display") }
        let paths = try JSONDecoder().decode([String].self, from: Data(contentsOf: folder.appendingPathComponent("source-files.json")))
        let work = display.visibleFrame
        let width = min(work.width * 0.29, 340)
        let window = NSWindow(contentRect: NSRect(x: work.minX + 44, y: work.midY - 145, width: width, height: 246),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Isolated drag source"
        let view = DragSourceView(paths: paths, folder: folder)
        window.contentView = view
        window.orderFrontRegardless()
        let coordinates = view.targets.map { rect in
            let location = view.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            let point = window.convertPoint(toScreen: location)
            return [point.x, display.frame.maxY - point.y]
        }
        try write(["pid": ProcessInfo.processInfo.processIdentifier, "quartzPoints": coordinates], folder, "source.json")
        app.run()
        window.close()
    }

    static func runDriver(_ folder: URL) throws {
        guard CGPreflightPostEventAccess(), CGPreflightListenEventAccess(), unlocked() else {
            throw ProbeFailure(errorDescription: "The desktop is locked or Quartz permissions are unavailable")
        }
        let initial = try read(folder, "preflight.json")
        let source = try read(folder, "source.json")
        let recipient = try read(folder, "destination.json")
        guard let prior = initial["pid"] as? pid_t,
              let sourcePID = source["pid"] as? pid_t, let recipientPID = recipient["pid"] as? pid_t,
              sourcePID != recipientPID, let starts = source["quartzPoints"] as? [[CGFloat]],
              let end = recipient["quartzPoint"] as? [CGFloat], starts.count == 3, end.count == 2 else {
            throw ProbeFailure(errorDescription: "Missing distinct source and recipient processes")
        }
        let point = CGPoint(x: end[0], y: end[1])
        let allowed = Set([prior, sourcePID, recipientPID])
        let observer = try InputObserver()
        let eventSource = CGEventSource(stateID: .combinedSessionState)
        let cursor = CGEvent(source: nil)?.location
        var holdingButton = false
        var holdingShift = false
        var successful = false

        func front() -> pid_t? { NSWorkspace.shared.frontmostApplication?.processIdentifier }
        func emit(_ event: CGEvent?, flags: CGEventFlags? = nil) {
            guard let event else { return }
            if let flags { event.flags = flags }
            event.setIntegerValueField(.eventSourceUserData, value: eventIdentity)
            event.post(tap: .cghidEventTap)
        }
        func mouse(_ type: CGEventType, at point: CGPoint, shifted: Bool = false) {
            emit(CGEvent(mouseEventSource: eventSource, mouseType: type, mouseCursorPosition: point, mouseButton: .left),
                 flags: shifted ? .maskShift : [])
        }
        func shift(_ down: Bool) {
            let event = CGEvent(keyboardEventSource: eventSource, virtualKey: 56, keyDown: down)
            event?.type = .flagsChanged
            emit(event, flags: down ? .maskShift : [])
        }
        func pump(_ seconds: TimeInterval) throws {
            let until = Date(timeIntervalSinceNow: seconds)
            repeat {
                CFRunLoopRunInMode(.defaultMode, 0.012, true)
                guard observer.interruption == nil else {
                    throw ProbeFailure(errorDescription: observer.interruption)
                }
                guard unlocked(), let active = front(), allowed.contains(active),
                      !FileManager.default.fileExists(atPath: folder.appendingPathComponent("dialog.json").path) else {
                    throw ProbeFailure(errorDescription: "An unrelated application, dialog or locked session interrupted the drag")
                }
            } while Date() < until
        }
        defer {
            if holdingButton {
                if let active = front(), active == sourcePID || active == recipientPID {
                    emit(CGEvent(keyboardEventSource: eventSource, virtualKey: 53, keyDown: true))
                    emit(CGEvent(keyboardEventSource: eventSource, virtualKey: 53, keyDown: false))
                }
                if let position = CGEvent(source: nil)?.location { mouse(.leftMouseUp, at: position) }
            }
            if holdingShift { shift(false) }
            if successful, let cursor { mouse(.mouseMoved, at: cursor) }
            if observer.interruption == nil, unlocked(), let active = front(), active == sourcePID || active == recipientPID {
                _ = NSRunningApplication(processIdentifier: prior)?.activate(options: [])
            }
        }
        var completed: [[String: Any]] = []
        for (index, coordinate) in starts.enumerated() {
            let start = CGPoint(x: coordinate[0], y: coordinate[1])
            try pump(0.05)
            mouse(.mouseMoved, at: start)
            try pump(0.1)
            shift(true)
            holdingShift = true
            try pump(0.08)
            let shiftSeen = CGEventSource.flagsState(.combinedSessionState).contains(.maskShift)
            mouse(.leftMouseDown, at: start, shifted: true)
            holdingButton = true
            try pump(0.08)
            for step in 1...24 {
                let fraction = CGFloat(step) / 24
                mouse(.leftMouseDragged, at: CGPoint(x: start.x + (point.x - start.x) * fraction,
                                                     y: start.y + (point.y - start.y) * fraction), shifted: true)
                try pump(0.025)
            }
            try pump(0.16)
            mouse(.leftMouseUp, at: point, shifted: true)
            holdingButton = false
            let resultFile = "source-result-\(index).json"
            let resultURL = folder.appendingPathComponent(resultFile)
            let deadline = Date(timeIntervalSinceNow: 3)
            while !FileManager.default.fileExists(atPath: resultURL.path), Date() < deadline { try pump(0.03) }
            try pump(0.05)
            shift(false)
            holdingShift = false
            let result = try read(folder, resultFile)
            guard result["operation"] as? UInt == NSDragOperation.copy.rawValue,
                  result["outsideApplication"] as? Bool == true else {
                throw ProbeFailure(errorDescription: "The native drag did not complete as a cross-application Copy: \(result)")
            }
            completed.append(["shiftVisibleToQuartzBeforeMouseDown": shiftSeen, "sourceResult": result])
        }
        try write(["sourcePID": sourcePID, "destinationPID": recipientPID, "drags": completed], folder, "driver.json")
        successful = true
    }

    static func unlocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              session["CGSSessionScreenIsLocked"] as? Bool != true,
              session["kCGSessionOnConsoleKey"] as? Bool != false else { return false }
        return NSWorkspace.shared.frontmostApplication?.bundleIdentifier != "com.apple.loginwindow"
    }
    static func read(_ folder: URL, _ name: String) throws -> [String: Any] {
        let value = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent(name)))
        guard let data = value as? [String: Any] else { throw ProbeFailure(errorDescription: "Invalid evidence: \(name)") }
        return data
    }
    static func write(_ data: [String: Any], _ folder: URL, _ name: String) throws {
        try JSONSerialization.data(withJSONObject: data, options: [.sortedKeys])
            .write(to: folder.appendingPathComponent(name), options: .atomic)
    }
}

@MainActor private final class DragSourceView: NSView, NSDraggingSource {
    let paths: [String]
    let folder: URL
    let labels = ["Project file", "External file", "External folder"]
    var targets: [NSRect] {
        labels.indices.map { NSRect(x: 22, y: bounds.height - 65 - CGFloat($0 * 72), width: bounds.width - 44, height: 49) }
    }
    private var picked: Int?
    private var active = false
    private var outsideApplication = false

    init(paths: [String], folder: URL) {
        self.paths = paths
        self.folder = folder
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
        for (index, rect) in targets.enumerated() {
            NSColor.controlBackgroundColor.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
            labels[index].draw(at: NSPoint(x: rect.minX + 16, y: rect.midY - 8),
                               withAttributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.labelColor])
        }
    }

    override func mouseDown(with event: NSEvent) {
        picked = targets.firstIndex { $0.contains(convert(event.locationInWindow, from: nil)) }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDragged(with event: NSEvent) {
        guard let picked, paths.indices.contains(picked), !active else { return }
        active = true
        outsideApplication = false
        let path = paths[picked]
        let item = NSDraggingItem(pasteboardWriter: URL(fileURLWithPath: path) as NSURL)
        let current = convert(event.locationInWindow, from: nil)
        let icon = NSWorkspace.shared.icon(forFile: path)
        item.setDraggingFrame(NSRect(x: current.x - 16, y: current.y - 16, width: 32, height: 32), contents: icon)
        let session = beginDraggingSession(with: [item], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = false
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        if context == .outsideApplication { outsideApplication = true }
        return .copy
    }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if let picked {
            try? SystemDrag.write(["operation": operation.rawValue, "outsideApplication": outsideApplication,
                                   "screenPoint": [screenPoint.x, screenPoint.y]],
                                  folder, "source-result-\(picked).json")
        }
        active = false
        picked = nil
    }
}

private final class InputObserver {
    var interruption: String?
    private var tap: CFMachPort?
    private var lastExternalMove: CGPoint?
    private let monitored: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .leftMouseUp,
        .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp, .mouseMoved, .leftMouseDragged,
        .rightMouseDragged, .otherMouseDragged, .scrollWheel]

    init() throws {
        let mask = monitored.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let received = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                               eventsOfInterest: mask, callback: captureInput,
                                               userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            throw ProbeFailure(errorDescription: "Could not monitor interruptions without changing user input")
        }
        tap = received
        CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, received, 0), .defaultMode)
        CGEvent.tapEnable(tap: received, enable: true)
    }

    deinit { if let tap { CFMachPortInvalidate(tap) } }

    func observe(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            interruption = "The input interruption monitor stopped"
            return
        }
        guard event.getIntegerValueField(.eventSourceUserData) != eventIdentity,
              event.getIntegerValueField(.eventSourceUnixProcessID) != getpid() else { return }
        if type == .mouseMoved {
            if let previous = lastExternalMove, hypot(previous.x - event.location.x, previous.y - event.location.y) > 6 {
                interruption = "An external pointer movement interrupted the probe"
            }
            lastExternalMove = event.location
        } else {
            interruption = "An external keyboard or pointer event interrupted the probe"
        }
    }
}

private func captureInput(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent, _ context: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    if let context { Unmanaged<InputObserver>.fromOpaque(context).takeUnretainedValue().observe(type, event) }
    return Unmanaged.passUnretained(event)
}
