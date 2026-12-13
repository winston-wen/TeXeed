import AppKit

@main @MainActor
private struct HistoryFocus {
    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task {
            var results: [[String]] = []
            for (left, sidebar, source) in [(false, true, false), (false, false, false),
                                             (true, true, false), (true, true, true)] {
                results.append(run(left: left, sidebar: sidebar, source: source))
            }
            let sidebar = "TeXeed.SidebarDivider", split = "TeXeed.PreviewDivider"
            precondition(results == [[sidebar, split, split], [split, split, split],
                                     ["预览", sidebar, split], ["预览", "history-main.tex", "显示对应预览"]],
                         "History Tab paths changed: \(results)")
            print(String(decoding: try! JSONEncoder().encode(results), as: UTF8.self))
            exit(0)
        }
        NSApp.run()
    }

    static func run(left: Bool, sidebar: Bool, source: Bool) -> [String] {
        let window = TeXeedWindow(contentRect: NSRect(x: -4000, y: 20, width: 1540, height: 900),
                                   styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let host = WorkspaceView(frame: window.contentLayoutRect)
        window.contentView = host
        window.alphaValue = 0
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        let path = "/synthetic/history-main.tex", history = "texeed://ai-history"
        host.setTabs([.init(path: path, title: "history-main.tex", selected: true, showsPreview: true)],
                     selection: { _ in }, close: { _ in }, show: { _ in })
        host.setPreviewTabs([.init(path: path, title: "预览"), .init(path: history, title: "AI 历史")],
                            selection: { _ in }, close: { _ in })
        let pane = AIHistoryView(frame: .zero)
        if left {
            host.placeBaseTab(history, in: .left, at: nil)
            if source { host.placeBaseTab(WorkspaceView.sourceTabKey(path), in: .right, at: nil) }
        }
        host.activateBaseTab(history)
        host.restoreSidebar(visible: sidebar, width: 275)
        host.updateBaseVisibility()
        host.showBaseTab(in: left ? .left : .right, view: pane)
        if !left || source {
            host.showSourceTab(in: left ? .right : .left, path: path, text: "Draft", wrap: true, editable: true)
        } else {
            host.showBaseTab(in: .right, view: host.pdfPreview(in: .right))
        }
        host.layoutSubtreeIfNeeded()
        pane.onFocusAfterPaging = { [weak pane, weak host] in
            guard let pane, let host else { return false }
            return host.advanceHistoryFocus(from: pane)
        }
        func findPage(_ view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.accessibilityLabel() == "历史页码" { return field }
            for child in view.subviews {
                if let result = findPage(child) { return result }
            }
            return nil
        }
        guard let page = findPage(pane), window.makeFirstResponder(page) else { return ["missing page"] }
        return (0..<3).map { _ in
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48)!
            window.sendEvent(event)
            if let button = window.firstResponder as? NSButton { return button.accessibilityLabel() ?? button.title }
            return (window.firstResponder as? NSView)?.accessibilityIdentifier() ?? "window"
        }
    }
}
