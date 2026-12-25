import AppKit

@main @MainActor private enum AttachmentPickerProbe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        Task {
            do {
                try await verify(URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true))
                print("PASS native attachment picker titles, cardinality, ownership and cancellation")
                exit(0)
            } catch {
                fputs("\(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        NSApp.run()
    }

    static func verify(_ root: URL) async throws {
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 760, height: 580),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.orderFront(nil)
        defer { window.close() }
        let variants: [(AIComposerAttachmentPicker, String, Bool)] = [
            (.upload, "选择附件", false), (.reference, "选择要引用的文件", false),
            (.directory, "选择附件文件夹", true)
        ]
        for (kind, title, folders) in variants {
            let panel = kind.makePanel(projectRoot: root.path)
            panel.alphaValue = 0
            try check(panel.title == title && panel.canChooseDirectories == folders &&
                      panel.canChooseFiles != folders && panel.allowsMultipleSelection != folders,
                      "Unexpected configuration for \(kind.rawValue)")
            try check(panel.directoryURL?.standardizedFileURL == root.standardizedFileURL,
                      "Picker did not start in the test project")
            var result: NSApplication.ModalResponse?
            panel.beginSheetModal(for: window) { result = $0 }
            try await until("picker owned by test window") {
                window.attachedSheet === panel && panel.sheetParent === window
            }
            panel.cancel(nil)
            try await until("completion after cancellation") { result != nil && window.attachedSheet == nil }
            try check(result == .cancel, "Cancellation unexpectedly accepted the picker")
        }
    }

    static func until(_ description: String, _ test: () -> Bool) async throws {
        for _ in 0..<100 {
            if test() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure(errorDescription: "Timed out: \(description)")
    }

    static func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw Failure(errorDescription: message) }
    }
}
