import AppKit
import Darwin

@MainActor private final class TestWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum CaptionProbe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    struct Popup {
        let menu: NSMenu
        let started: UInt64
    }

    @MainActor final class Tracking {
        var popups: [Popup] = []
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do { try await run(app); exit(0) }
            catch { fputs("FAIL \(error.localizedDescription)\n", stderr); exit(1) }
        }
        app.run()
    }

    static func run(_ app: NSApplication) async throws {
        let baseline = CommandLine.arguments.contains("--baseline")
        let measure = CommandLine.arguments.contains("--measure")
        let nativeControl = CommandLine.arguments.contains("--native-control")
        let workArea = try need(NSScreen.main?.visibleFrame, "Missing screen work area")
        let ordinary = NSRect(x: workArea.minX + 100, y: workArea.minY + 70, width: 620, height: 472)
        let styles: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
        let autosave = "CaptionProbe-\(UUID().uuidString)"
        let window = TestWindow(contentRect: .zero, styleMask: styles, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.minSize = NSSize(width: 280, height: 320)
        window.setFrame(ordinary, display: false)
        window.setFrameAutosaveName(autosave)
        let content = try need(window.contentView, "Missing caption probe content")
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 240, height: 180))
        editor.string = "TeXeed source selection"
        content.addSubview(editor)
        window.orderBack(nil)
        window.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: 7, length: 6))
        var states: [Bool] = []
        #if CAPTION_CANDIDATE
        window.enableCaptionMenu(maximized: false) { states.append($0) }
        #endif
        let tracking = Tracking()
        let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
                                                               object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                guard let menu = note.object as? NSMenu else { return }
                tracking.popups.append(Popup(menu: menu, started: DispatchTime.now().uptimeNanoseconds))
                let timer = Timer(timeInterval: 0.025, repeats: false) { _ in
                    MainActor.assumeIsolated { menu.cancelTrackingWithoutAnimation() }
                }
                RunLoop.main.add(timer, forMode: .eventTracking)
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        func caption(_ x: CGFloat) -> NSPoint {
            NSPoint(x: x, y: (window.contentLayoutRect.maxY + window.frame.height) / 2)
        }
        func click(_ point: NSPoint, control: Bool = false) throws {
            let gesture: [NSEvent.EventType] = control ? [.leftMouseDown, .leftMouseUp] : [.rightMouseDown, .rightMouseUp]
            for type in gesture {
                let event = try need(NSEvent.mouseEvent(with: type, location: point, modifierFlags: control ? .control : [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "Could not construct pointer event")
                app.sendEvent(event)
            }
        }
        func key(_ code: UInt16, characters: String) throws {
            let event = try need(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: code), "Could not construct keyboard event")
            app.sendEvent(event)
        }
        func choose(_ title: String) throws {
            let item = try need(tracking.popups.last?.menu.item(withTitle: title), "Missing \(title)")
            let action = try need(item.action, "Missing \(title) action")
            try check(item.isEnabled && app.sendAction(action, to: item.target, from: item), "Could not activate \(title)")
        }
        func outline() -> NSRect? {
            app.windows.first {
                $0.isVisible && $0.contentView?.accessibilityIdentifier() == "TeXeed.CaptionAdjustment"
            }?.frame
        }
        func heap() -> Int {
            var info = malloc_statistics_t()
            malloc_zone_statistics(nil, &info)
            return Int(info.size_in_use)
        }
        func views(_ view: NSView) -> Int {
            guard !view.isHiddenOrHasHiddenAncestor, !view.visibleRect.isEmpty else { return 0 }
            return 1 + view.subviews.map(views).reduce(0, +)
        }

        try await Task.sleep(for: .milliseconds(225))
        let initialHeap = heap()
        let start = DispatchTime.now().uptimeNanoseconds
        if nativeControl {
            let control = NSMenu()
            control.autoenablesItems = false
            for title in ["还原", "移动", "大小", "最小化", "最大化", "", "关闭"] {
                let item = title.isEmpty ? .separator() : NSMenuItem(title: title, action: nil, keyEquivalent: "")
                item.isEnabled = !title.isEmpty && title != "还原"
                control.addItem(item)
            }
            control.popUp(positioning: nil, at: content.convert(caption(310), from: nil), in: content)
        } else {
            try click(caption(310))
        }
        let ended = DispatchTime.now().uptimeNanoseconds
        if measure {
            try check((baseline && !nativeControl) == tracking.popups.isEmpty, "Measured caption menu has the wrong presence")
            let menuItemCount = tracking.popups.first?.menu.items.count ?? 0
            let result: [String: Any] = ["trackingMs": Double((tracking.popups.first?.started ?? ended) - start) / 1e6,
                "settledMs": Double(ended - start) / 1e6, "heapBytes": heap() - initialHeap,
                "mainViews": window.contentView.map(views) ?? 0, "menuItems": menuItemCount]
            print(String(decoding: try JSONSerialization.data(withJSONObject: result, options: .sortedKeys), as: UTF8.self))
            return
        }
        let menu = try need(tracking.popups.first?.menu, "Caption did not open an AppKit menu")
        try check(menu.items.map(\.title) == ["还原", "移动", "大小", "最小化", "最大化", "", "关闭"], "Caption command order changed")
        try check(menu.items.map(\.isEnabled) == [false, true, true, true, true, false, true], "Normal-state command availability changed")
        try check(window.firstResponder === editor && editor.selectedRange() == NSRange(location: 7, length: 6),
                  "The caption menu moved source focus or changed its selection")
        try click(NSPoint(x: 310, y: window.contentLayoutRect.maxY - 2))
        try check(tracking.popups.count == 1, "A content-area click opened the caption menu")
        try click(caption(16), control: true)
        try check(tracking.popups.count == 2, "Control-click did not reach the caption menu over a title-bar button")

        let original = window.frame
        try choose("移动")
        try key(124, characters: "\u{F703}")
        try check(window.frame == original && outline()?.minX == original.minX + 11,
                  "The move outline did not use the original Right step")
        try key(53, characters: "\u{1b}")
        try check(window.frame == original && outline() == nil, "Escape did not discard the move")
        try click(caption(310))
        try choose("大小")
        try key(124, characters: "\u{F703}")
        try check(window.frame == original && outline() == original, "The first size arrow should choose an edge without moving it")
        try key(124, characters: "\u{F703}")
        try check(window.frame == original && outline()?.width == original.width + 11 && outline()?.minX == original.minX,
                  "The next size arrow did not move the right outline edge")
        try key(123, characters: "\u{F702}")
        try check(outline() == original, "The right outline edge did not return to its original position")
        try key(53, characters: "\u{1b}")
        try check(window.frame == original && outline() == nil, "Escape did not discard the resize")

        try click(caption(310))
        try choose("大小")
        try key(123, characters: "\u{F702}")
        try key(123, characters: "\u{F702}")
        try check(window.frame == original && outline()?.minX == original.minX - 11 && outline()?.maxX == original.maxX,
                  "The left outline edge did not move independently")
        try key(124, characters: "\u{F703}")
        try check(outline() == original, "The left outline edge did not return to its original position")
        try key(53, characters: "\u{1b}")

        try click(caption(310))
        try choose("大小")
        try key(124, characters: "\u{F703}")
        try key(124, characters: "\u{F703}")
        try key(36, characters: "\r")
        try check(window.frame.width == original.width + 11 && window.frame.minX == original.minX && outline() == nil,
                  "Return did not commit the proposed right edge")
        window.setFrame(original, display: true)

        try click(caption(310))
        let screen = try need(window.screen ?? NSScreen.main, "Missing screen work area")
        try choose("最大化")
        try check(window.frame == screen.visibleFrame && states == [true], "Maximize did not fill the work area")
        try click(caption(window.frame.width / 2))
        try check(tracking.popups.last?.menu.items.map(\.isEnabled) == [true, false, false, true, false, false, true],
                  "Maximized-state command availability changed")
        try choose("还原")
        try check(window.frame == original && window.frameAutosaveName == autosave && states == [true, false],
                  "Restore did not recover the original saved frame")

        try click(caption(310))
        try choose("最大化")
        let reopened = TestWindow(contentRect: NSRect(x: 350, y: 200, width: 410, height: 420),
                                  styleMask: styles, backing: .buffered, defer: false)
        reopened.isReleasedWhenClosed = false
        reopened.setFrameAutosaveName(autosave)
        try check(reopened.frame == original, "Persisted frame was replaced by the maximized work area")
        #if CAPTION_CANDIDATE
        reopened.enableCaptionMenu(maximized: states.last == true) { _ in }
        #endif
        try check(reopened.frame == screen.visibleFrame, "Reopening did not restore maximized state")
        reopened.zoom(nil)
        try check(reopened.frame == original, "Restoring after reopening lost the pre-maximize frame")
        reopened.setFrameAutosaveName("")
        reopened.close()

        try click(caption(window.frame.width / 2))
        try choose("最小化")
        for _ in 0..<30 where !window.isMiniaturized { try await Task.sleep(for: .milliseconds(20)) }
        try check(window.isMiniaturized, "Minimize did not miniaturize the isolated window")
        window.deminiaturize(nil)
        try check(window.frame == screen.visibleFrame, "Deminiaturizing did not retain the maximized frame")

        try click(caption(window.frame.width / 2))
        try choose("关闭")
        try check(!window.isVisible, "Close did not close the isolated window")
        print("PASS AppKit caption mouse routing, Move/Size, Esc, and exact maximize/restore")
    }

    static func need<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }

    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }
}
