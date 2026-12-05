import AppKit

@main @MainActor private enum SystemDestination {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do { try await run(URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)) }
            catch {
                FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
                exit(1)
            }
        }
        app.run()
    }

    static func run(_ folder: URL) async throws {
        let display = try need(NSScreen.screens.first, "Missing main display")
        let work = display.visibleFrame
        let width = min(work.width * 0.57, 810)
        let height = min(work.height - 90, 600)
        let window = NSWindow(contentRect: NSRect(x: work.maxX - width - 36, y: work.minY + 44,
                                                 width: width, height: height),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "TeXeed attachment verification"
        let view = AIWorkspaceView(frame: .zero)
        window.contentView = view
        let controller = AIWorkspaceController(view: view, window: window)
        defer { window.close(); controller.close() }
        controller.show(root: folder.appendingPathComponent("project").path, selecting: "fixture")
        let deadline = Date(timeIntervalSinceNow: 10)
        while view.draft != "保留草稿并验证系统拖放。" {
            guard Date() < deadline else { throw BridgeError(message: "The B62 composer did not load the isolated draft") }
            try await Task.sleep(for: .milliseconds(25))
        }
        let composer = try need(descendants(view).compactMap { $0 as? AIComposer }.first, "Missing B62 composer")
        let forward = try need(composer.addAttachments, "Missing B62 attachment handler")
        var observed: [[String: Any]] = []
        composer.addAttachments = { items in
            let flags = NSEvent.modifierFlags
            observed.append(["shift": flags.contains(.shift), "modifierFlags": flags.rawValue,
                             "items": items.map { ["kind": $0.kind, "path": $0.path ?? ""] }])
            try? write(observed, folder.appendingPathComponent("received.json"))
            forward(items)
        }
        window.orderFrontRegardless()
        view.layoutSubtreeIfNeeded()
        let rect = composer.visibleRect
        guard !rect.isEmpty else { throw BridgeError(message: "The production composer was outside its viewport") }
        let local = composer.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        let global = window.convertPoint(toScreen: local)
        try write(["pid": ProcessInfo.processInfo.processIdentifier,
                   "quartzPoint": [global.x, display.frame.maxY - global.y]],
                  folder.appendingPathComponent("destination.json"))
        while !FileManager.default.fileExists(atPath: folder.appendingPathComponent("stop").path) {
            if window.attachedSheet != nil {
                try write(["reason": "An attachment dialog appeared"], folder.appendingPathComponent("dialog.json"))
                return
            }
            try await Task.sleep(for: .milliseconds(35))
        }
        NSApp.stop(nil)
    }

    static func descendants(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(descendants) }
    static func need<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw BridgeError(message: message) }
        return value
    }
    static func write(_ value: Any, _ url: URL) throws {
        try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]).write(to: url, options: .atomic)
    }
}
