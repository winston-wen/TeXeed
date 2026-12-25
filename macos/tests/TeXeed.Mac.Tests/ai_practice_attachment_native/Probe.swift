import AppKit
import Darwin

@main @MainActor private enum PracticeAttachmentProbe {
    private struct Failure: LocalizedError { let errorDescription: String? }
    private static let stages = ["opened", "both", "chosen", "locked", "unlocked", "reopened"]

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task {
            do {
                let result = try await run()
                let output = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
                print(String(decoding: output, as: UTF8.self))
                exit(0)
            } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
        }
        app.run()
    }

    private static func run() async throws -> [String: Any] {
        let source = URL(fileURLWithPath: CommandLine.arguments[1])
        let fields = try JSONDecoder().decode([String: AIPracticeField].self, from: Data(contentsOf: source))
        let historical = CommandLine.arguments.contains("--before")
        let window = NSWindow(contentRect: NSRect(x: -2200, y: -1000, width: 460, height: 130),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let view = NSView(frame: window.contentView!.bounds)
        window.contentView = view
        let row = AIPracticeControl(field: try field("opened", from: fields))
        row.frame = NSRect(x: 20, y: 16, width: 350, height: 28)
        view.addSubview(row)
        view.layoutSubtreeIfNeeded()
        guard let button = views(in: row).compactMap({ $0 as? NSButton }).first else {
            throw Failure(errorDescription: "No native attachment button")
        }
        let expected = ["整理笔记 · 添加附件", "整理笔记 · 添加附件 · 已选择 2 项", "整理笔记 · 添加附件 · 已选择 1 项",
                        "整理笔记 · 添加附件 · 已提交 1 项", "整理笔记 · 添加附件 · 上次提交 1 项",
                        "整理笔记 · 添加附件 · 上次提交 1 项"]
        var title: [String] = [], details: [String] = [], enabled: [Bool] = []
        let bytes = heap()
        let started = ProcessInfo.processInfo.systemUptime
        for stage in stages {
            row.apply(try field(stage, from: fields), enabled: true)
            view.layoutSubtreeIfNeeded()
            title.append(button.title)
            details.append(button.toolTip ?? "")
            enabled.append(button.isEnabled)
        }
        let dispatch = (ProcessInfo.processInfo.systemUptime - started) * 1000
        try await Task.sleep(for: .milliseconds(45))
        view.layoutSubtreeIfNeeded()
        let settled = (ProcessInfo.processInfo.systemUptime - started) * 1000
        let liveBytes = heap() - bytes
        let controls = views(in: row).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor }.count
        let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        let actionTitles = ["上传文件", "引用文件", "引用文件夹"]
        var actions: [String] = []
        row.onAttachment = { actions.append($0) }
        var rightTitles: [String], controlTitles: [String], openActions: [String]
        if let provider = button as? any TeXeedPointerContextMenu {
            func shownRows(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags = []) throws -> [NSButton] {
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else {
                    throw Failure(errorDescription: "Missing pointer event")
                }
                provider.preparePointerContextMenu(event)
                provider.presentPointerContextMenu(event)
                return NSApp.windows.last { $0.accessibilityIdentifier() == "TeXeed.AI.PracticeFileMenu" }
                    .flatMap { $0.contentView }.map { views(in: $0).compactMap { $0 as? NSButton } } ?? []
            }
            let right = try shownRows(.rightMouseUp)
            rightTitles = right.map(\.title)
            right.first?.performClick(nil)
            let control = try shownRows(.leftMouseUp, .control)
            controlTitles = control.map(\.title)
            control.dropFirst().first?.performClick(nil)
            try shownRows(.rightMouseUp).last?.performClick(nil)
            openActions = actions
            row.apply(try field("locked", from: fields), enabled: true)
            try require(!provider.ownsPointerContextMenu, "Locked attachment retained an actionable menu")
            for item in right { item.performClick(nil) }
        } else {
            let right = try menu(for: .rightMouseDown, flags: [], button: button, point: point, window: window)
            let control = try menu(for: .leftMouseDown, flags: .control, button: button, point: point, window: window)
            try require(right === control && button.menu === right, "Pointer gestures did not resolve one menu")
            rightTitles = right.items.map(\.title)
            controlTitles = control.items.map(\.title)
            for item in right.items {
                if let action = item.action { NSApp.sendAction(action, to: item.target, from: item) }
            }
            openActions = actions
            row.apply(try field("locked", from: fields), enabled: true)
            for item in right.items {
                if let action = item.action { NSApp.sendAction(action, to: item.target, from: item) }
            }
        }
        if !historical {
            try require(title == expected, "Unexpected displayed state \(title)")
            try require(details[2].contains("待发送：notes.txt\n未勾选：additional.txt") &&
                        details[3].contains("本次提交：\nnotes.txt") && !details[3].contains("additional.txt") &&
                        details[4].contains("上次提交（不会自动再次上传）：\nnotes.txt\n未勾选：additional.txt"), "Attachment tooltips differed: \(details)")
            try require(details[4] == details[5] && enabled == [true, true, true, false, true, true], "Reopen changed the form state")
            try require(rightTitles == actionTitles && controlTitles == rightTitles,
                        "Pointer gestures do not share the exercise menu")
            try require(openActions == ["upload", "file", "directory"] && actions == openActions, "Picker dispatched in the wrong lock state")
            try require(!window.isVisible && !NSApp.isActive, "The probe exposed a desktop window")
        }
        return ["titles": title, "details": details, "enabled": enabled, "menuActions": openActions,
                "rightMenu": rightTitles, "controlMenu": controlTitles, "lockedActions": actions.count - openActions.count,
                "dispatchMS": dispatch, "settledMS": settled, "liveBytesChanged": liveBytes, "visibleControls": controls]
    }

    private static func field(_ name: String, from fields: [String: AIPracticeField]) throws -> AIPracticeField {
        guard let result = fields[name] else { throw Failure(errorDescription: "Missing attachment stage \(name)") }
        return result
    }

    private static func menu(for type: NSEvent.EventType, flags: NSEvent.ModifierFlags,
                             button: NSButton, point: NSPoint, window: NSWindow) throws -> NSMenu {
        guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
              let menu = button.menu(for: event) else { throw Failure(errorDescription: "The attachment button did not resolve its own menu") }
        return menu
    }

    private static func require(_ result: Bool, _ message: String) throws {
        if !result { throw Failure(errorDescription: message) }
    }

    private static func views(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views(in:)) }

    private static func heap() -> Int64 {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int64(stats.size_in_use)
    }
}
