import AppKit
import Darwin

@main @MainActor
private enum SidebarContextProbe {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    @MainActor private final class MenuEscape {
        var armed = false
        var usedFallback = false
        private var keyTimer: Timer?
        private var fallback: Timer?

        func schedule(for menu: NSMenu) {
            let keyTimer = Timer(timeInterval: 0.035, repeats: false) { _ in
                MainActor.assumeIsolated {
                    if let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                        characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53) {
                        NSApp.postEvent(key, atStart: true)
                    }
                }
            }
            self.keyTimer = keyTimer
            RunLoop.main.add(keyTimer, forMode: .eventTracking)
            let fallback = Timer(timeInterval: 0.2, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.usedFallback = true
                    menu.cancelTrackingWithoutAnimation()
                }
            }
            self.fallback = fallback
            RunLoop.main.add(fallback, forMode: .eventTracking)
        }

        func stop() {
            keyTimer?.invalidate()
            fallback?.invalidate()
            keyTimer = nil
            fallback = nil
            armed = false
        }
    }

    static func main() {
        let app = NSApplication.shared
        let keyboardFiles = CommandLine.arguments.contains("--keyboard-files")
        app.setActivationPolicy(keyboardFiles ? .prohibited : .accessory)
        Task { @MainActor in
            do {
                let baseline = CommandLine.arguments.contains("--before")
                let output: [String: Any]
                if CommandLine.arguments.contains("--rail-order") {
                    output = try await reorderRail(app, baseline: baseline)
                } else if keyboardFiles || CommandLine.arguments.contains("--project-files") {
                    output = try await projectFileMenus(app, baseline: baseline, keyboard: keyboardFiles)
                } else {
                    output = try await run(app, baseline: baseline)
                }
                print(String(decoding: try JSONSerialization.data(withJSONObject: output, options: .sortedKeys), as: UTF8.self))
                exit(0)
            } catch {
                fputs("\(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    private static func reorderRail(_ app: NSApplication, baseline: Bool) async throws -> [String: Any] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("texeed-rail-order-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let preferences = ExplorerPreferences(root: folder)
        let frame = NSRect(x: -2400, y: 40, width: 1040, height: 675)
        let window = TeXeedWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let workspace = WorkspaceView(frame: NSRect(origin: .zero, size: frame.size))
        window.contentView = workspace
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        workspace.restoreSidebar(visible: true, width: 250)
        workspace.layoutSubtreeIfNeeded()
        let host = try unwrap(views(in: workspace).first { $0.accessibilityIdentifier() == "TeXeed.SidebarRail" }, "Missing icon rail")
        let stack = try unwrap(host.subviews.compactMap { $0 as? NSStackView }.first, "Missing icon stack")
        var saves = 0
        var selections = 0
        var writeFailure: Error?
        workspace.onSidebarOrder = { order in
            saves += 1
            do { try preferences.writeOrder(order) } catch { writeFailure = error }
        }
        workspace.onMode = { _ in selections += 1 }
        #if RAIL_ESCAPE
        window.onCancelPointerGesture = { [weak workspace] in workspace?.cancelSidebarReorder() ?? false }
        #endif

        func order() -> [String] {
            stack.arrangedSubviews.compactMap { SidebarMode(rawValue: $0.tag)?.key }
        }

        func dragFirst(through points: [NSPoint], release: NSPoint, escape: Bool = false) async throws -> [String: Any] {
            workspace.layoutSubtreeIfNeeded()
            let first = try unwrap(stack.arrangedSubviews.first, "The rail has no drag origin")
            let start = first.convert(NSPoint(x: first.bounds.midX, y: first.bounds.midY), to: nil)
            let screenPoints = points.map { host.convert($0, to: nil) }
            let end = host.convert(release, to: nil)
            let timestamp = ProcessInfo.processInfo.systemUptime
            func event(_ kind: NSEvent.EventType, at point: NSPoint, number: Int) throws -> NSEvent {
                try unwrap(NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                    timestamp: timestamp + Double(number) * 0.01, windowNumber: window.windowNumber, context: nil,
                    eventNumber: number, clickCount: 1, pressure: 1), "Cannot create rail drag event")
            }
            let beforeBytes = allocated()
            let clock = DispatchTime.now().uptimeNanoseconds
            let mouseUp = try event(.leftMouseUp, at: end, number: screenPoints.count + 1)
            var beforeEscape: [String] = []
            if escape {
                let key = try unwrap(NSEvent.keyEvent(with: .keyDown, location: end, modifierFlags: [],
                    timestamp: timestamp + 0.04, windowNumber: window.windowNumber, context: nil,
                    characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53),
                    "Cannot create Escape event")
                let pressEscape = Timer(timeInterval: 0.025, repeats: false) { _ in
                    MainActor.assumeIsolated {
                        beforeEscape = order()
                        window.sendEvent(key)
                        app.postEvent(mouseUp, atStart: true)
                    }
                }
                RunLoop.main.add(pressEscape, forMode: .common)
            } else {
                app.postEvent(mouseUp, atStart: true)
            }
            for (index, point) in screenPoints.enumerated().reversed() {
                app.postEvent(try event(.leftMouseDragged, at: point, number: index + 1), atStart: true)
            }
            app.sendEvent(try event(.leftMouseDown, at: start, number: 0))
            let synchronous = elapsed(clock)
            try await Task.sleep(for: .milliseconds(65))
            if let writeFailure { throw writeFailure }
            let controls = views(in: host).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            return ["order": order(), "savedOrder": preferences.loadOrder().map(\.key), "saves": saves, "selections": selections,
                    "synchronousMilliseconds": synchronous, "settledMilliseconds": elapsed(clock), "liveHeap": allocated() - beforeBytes,
                    "visibleControls": controls, "orderBeforeEscape": beforeEscape]
        }
        let initial = order()
        let blank = NSPoint(x: host.bounds.midX, y: host.bounds.midY)
        let outside = NSPoint(x: host.bounds.maxX + 40, y: blank.y)
        let intermediateY = host.convert(stack.arrangedSubviews[2].frame, from: stack).midY
        let intermediate = NSPoint(x: blank.x, y: intermediateY)
        try require(!stack.frame.contains(blank) && host.bounds.contains(blank), "Fixture did not reach the rail below its last icon")
        let committed = try await dragFirst(through: [intermediate, blank, blank], release: blank)
        let afterCommit = order()
        let cancelled = try await dragFirst(through: [intermediate, blank, outside], release: outside)
        let escaped = try await dragFirst(through: [intermediate, blank, blank], release: blank, escape: true)
        let centers = stack.arrangedSubviews.map { host.bounds.maxY - host.convert($0.frame, from: stack).midY }
        if !baseline {
            let expected = Array(initial.dropFirst()) + initial.prefix(1)
            try require(afterCommit == expected, "Dropping in the blank rail did not move the first icon to the end: \(afterCommit)")
            try require(cancelled["savedOrder"] as? [String] == expected && cancelled["order"] as? [String] == expected
                        && cancelled["saves"] as? Int == 1,
                        "Releasing outside the rail did not keep the saved order")
            try require(escaped["orderBeforeEscape"] as? [String] == Array(expected.dropFirst()) + expected.prefix(1)
                        && preferences.loadOrder().map(\.key) == expected && order() == expected && saves == 1,
                        "Escape did not cancel the in-progress reorder: \(escaped)")
            try require(selections == 0, "Dragging triggered a sidebar tab click")
            try require(zip(centers, [21.0, 57, 93, 129, 165, 201]).allSatisfy { abs($0 - $1) <= 0.5 },
                        "The icon centers did not match the Windows grid: \(centers)")
        }
        return ["initial": initial, "blankRail": committed, "outsideRail": cancelled, "escaped": escaped, "centers": centers]
    }

    private static func projectFileMenus(_ app: NSApplication, baseline: Bool, keyboard: Bool) async throws -> [String: Any] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("texeed-tree-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let project = folder.appendingPathComponent("Project", isDirectory: true)
        let section = project.appendingPathComponent("sections", isDirectory: true)
        try FileManager.default.createDirectory(at: section, withIntermediateDirectories: true)
        let child = section.appendingPathComponent("loaded.tex")
        let readOnly = section.appendingPathComponent("readonly.tex")
        let external = folder.appendingPathComponent("outside.tex")
        for file in [child, readOnly, external] { try Data("project fixture\n".utf8).write(to: file) }
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: readOnly.path)
        let linked = section.appendingPathComponent("external.tex")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: external)

        let frame = NSRect(x: -2400, y: 40, width: 1040, height: 675)
        let window = TeXeedWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if keyboard { window.alphaValue = 0 }
        let workspace = WorkspaceView(frame: NSRect(origin: .zero, size: frame.size))
        window.contentView = workspace
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        workspace.restoreSidebar(visible: true, width: 250)
        workspace.changeMode(.files, notify: false)
        let beforeLayout = allocated()
        let layoutStart = DispatchTime.now().uptimeNanoseconds
        workspace.setRows([SidebarRow(title: "sections", group: "file-sections", expanded: true),
                           SidebarRow(title: "loaded.tex", path: child.path, indent: 1),
                           SidebarRow(title: "readonly.tex", path: readOnly.path, indent: 1),
                           SidebarRow(title: "external.tex", path: linked.path, indent: 1)], empty: "")
        workspace.layoutSubtreeIfNeeded()
        let panel = try unwrap(views(in: workspace).first { $0.accessibilityIdentifier() == "TeXeed.SidebarPanel" }, "Missing sidebar panel")
        let table = try unwrap(views(in: panel).compactMap { $0 as? NSTableView }.first, "Missing sidebar table")
        table.layoutSubtreeIfNeeded()
        let layoutMilliseconds = elapsed(layoutStart)
        let layoutLiveHeap = allocated() - beforeLayout
        let controls = views(in: panel).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)

        var rowActivations: [String] = []
        var actions: [String] = []
        workspace.onRow = { rowActivations.append($0.title) }
        workspace.onOpenAsEntry = { actions.append("entry:" + URL(fileURLWithPath: $0).lastPathComponent) }
        workspace.onRenameFile = { actions.append("rename:" + URL(fileURLWithPath: $0).lastPathComponent) }
        workspace.canRenameFile = { true }
        workspace.onPriority = { path, _ in actions.append("priority:" + URL(fileURLWithPath: path).lastPathComponent) }

        var menus: [[String]] = []
        var enabled: [[Bool]] = []
        var menuMilliseconds: Double?
        var clickedAt = DispatchTime.now().uptimeNanoseconds
        var action: String?
        let menuEscape = MenuEscape()
        let observation = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
                                                                  object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                guard let menu = note.object as? NSMenu else { return }
                menus.append(menu.items.map(\.title))
                enabled.append(menu.items.map(\.isEnabled))
                menuMilliseconds = elapsed(clickedAt)
                if menuEscape.armed {
                    menuEscape.schedule(for: menu)
                    return
                }
                let selected = action
                let dismiss = Timer(timeInterval: 0.04, repeats: false) { _ in
                    MainActor.assumeIsolated {
                        menu.cancelTrackingWithoutAnimation()
                        if let selected, let item = menu.item(withTitle: selected), item.isEnabled {
                            menu.performActionForItem(at: menu.index(of: item))
                        }
                    }
                }
                RunLoop.main.add(dismiss, forMode: .eventTracking)
            }
        }
        defer { NotificationCenter.default.removeObserver(observation) }

        func click(row: Int?, control: Bool, invoke: String? = nil) async throws -> [String: Any] {
            let y = row.map { table.rect(ofRow: $0).midY } ?? (table.rect(ofRow: table.numberOfRows - 1).maxY + 25)
            let location = table.convert(CGPoint(x: 75, y: y), to: nil)
            menus.removeAll()
            enabled.removeAll()
            menuMilliseconds = nil
            clickedAt = DispatchTime.now().uptimeNanoseconds
            let beforeClick = allocated()
            action = invoke
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try unwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: control ? .control : [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: 1), "Missing project-menu event")
            }
            if control {
                app.postEvent(try event(.leftMouseUp), atStart: true)
                app.sendEvent(try event(.leftMouseDown))
            } else {
                app.sendEvent(try event(.rightMouseDown))
                app.sendEvent(try event(.rightMouseUp))
            }
            try await Task.sleep(for: .milliseconds(65))
            let commands = ["作为主文件打开", "重命名", "优先显示"]
            if !baseline {
                let file = row.map { $0 > 0 } ?? false
                try require(menus == (file ? [commands] : []), "Wrong menu for project row \(row ?? -1): \(menus)")
                try require(!file || enabled == [[true, true, true]], "Unexpected disabled commands in a TeX file context menu")
                try require(table.selectedRow == 1 && rowActivations.isEmpty, "Secondary click changed the project selection")
            }
            return ["menus": menus, "enabled": enabled, "selectedRow": table.selectedRow, "openedMilliseconds": menuMilliseconds as Any? ?? NSNull(),
                    "settledMilliseconds": elapsed(clickedAt), "settledLiveHeap": allocated() - beforeClick]
        }
        if keyboard {
            let commands = ["作为主文件打开", "重命名", "优先显示"]
            let measuring = CommandLine.arguments.contains("--measure-keyboard-files")
            let key = try unwrap(CGEvent(keyboardEventSource: nil, virtualKey: 109, keyDown: true), "Missing Quartz F10 event")
            key.flags = .maskShift
            let native = try unwrap(NSEvent(cgEvent: key), "Missing NSEvent Shift-F10")
            try require(native.keyCode == 109 && native.modifierFlags.contains(.shift), "The test did not build Shift-F10")
            let differentRow = table.convert(NSPoint(x: 75, y: table.rect(ofRow: 2).midY), to: nil)
            func snapshot() -> [String: Any] {
                ["titles": menus, "enabled": enabled, "focusedTable": window.firstResponder === table,
                 "selectedRow": table.selectedRow, "visibleControls": controls]
            }
            func keyEvent(_ rawCode: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags) throws -> NSEvent {
                try unwrap(NSEvent.keyEvent(with: .keyDown, location: differentRow, modifierFlags: modifiers,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: rawCode),
                    "Missing keyboard menu event")
            }
            func press(selected: Int?, focused: Bool = true, invoke: String? = nil,
                       modifiers: NSEvent.ModifierFlags = .shift) async throws -> [String: Any] {
                if let selected { table.selectRowIndexes(IndexSet(integer: selected), byExtendingSelection: false) }
                else { table.deselectAll(nil) }
                try require(window.makeFirstResponder(focused ? table : nil), "Could not set the requested focus")
                let event = try keyEvent(native.keyCode, native.charactersIgnoringModifiers ?? "", modifiers)
                menus.removeAll()
                enabled.removeAll()
                menuMilliseconds = nil
                action = invoke
                menuEscape.usedFallback = false
                menuEscape.armed = invoke == nil && !measuring
                clickedAt = DispatchTime.now().uptimeNanoseconds
                let heap = allocated()
                window.sendEvent(event)
                menuEscape.stop()
                try await Task.sleep(for: .milliseconds(65))
                let expected = !baseline && focused && (selected ?? 0) > 0 && modifiers == .shift
                try require(menus == (expected ? [commands] : []),
                            "Wrong keyboard menu for \(selected ?? -1), focused \(focused), modifiers \(modifiers): \(menus)")
                try require(!expected || enabled == [[true, true, true]], "The keyboard menu changed command availability")
                try require(table.selectedRow == (selected ?? -1) && rowActivations.isEmpty &&
                            ((window.firstResponder === table) == focused), "Keyboard menu changed selection, focus or opened a file")
                var result = snapshot()
                if expected && invoke == nil {
                    result["dismissal"] = measuring || menuEscape.usedFallback ? "cancelTracking" : "escape"
                }
                result["openedMilliseconds"] = menuMilliseconds
                result["settledMilliseconds"] = elapsed(clickedAt)
                result["settledLiveHeap"] = allocated() - heap
                return result
            }
            try require(window.makeFirstResponder(table), "Could not focus the native file tree")
            let right = try await click(row: 2, control: false, invoke: measuring ? nil : "重命名")
            try require(menus == [commands], "The ordinary right-click positive control did not open the production menu")
            var results: [String: Any] = ["right": right, "escape": try await press(selected: 1)]
            if !measuring {
                results["openAsEntry"] = try await press(selected: 1, invoke: "作为主文件打开")
                results["rename"] = try await press(selected: 1, invoke: "重命名")
                results["priority"] = try await press(selected: 1, invoke: "优先显示")
                results["directory"] = try await press(selected: 0)
                results["noSelection"] = try await press(selected: nil)
                results["otherFocus"] = try await press(selected: 1, focused: false)
                results["extraModifiers"] = try await press(selected: 1, modifiers: [.control, .shift])
                let control = try await click(row: 2, control: true, invoke: "优先显示")
                try require(menus == [commands], "Control-click stopped opening the existing production menu")
                results["control"] = control
                let keyboardActions = baseline ? [] : ["entry:loaded.tex", "rename:loaded.tex", "priority:loaded.tex"]
                try require(actions == ["rename:readonly.tex"] + keyboardActions + ["priority:readonly.tex"],
                            "A keyboard or pointer action used a different file: \(actions)")
            }
            try require(!app.isActive && window.alphaValue == 0 && NSWorkspace.shared.frontmostApplication?.processIdentifier == front,
                        "The keyboard menu test changed the foreground application")
            results["actions"] = actions
            results["fileSelectionUnchanged"] = rowActivations.isEmpty
            return results
        }
        let locations: [(String, Int?)] = [("folder", 0), ("loaded", 1), ("readOnly", 2), ("externalLink", 3), ("blank", nil)]
        var results: [String: Any] = [:]
        for (label, row) in locations {
            results[label + "Right"] = try await click(row: row, control: false)
            results[label + "Control"] = try await click(row: row, control: true)
        }
        results["priorityRight"] = try await click(row: 2, control: false, invoke: "优先显示")
        results["entryControl"] = try await click(row: 1, control: true, invoke: "作为主文件打开")
        results["renameRight"] = try await click(row: 2, control: false, invoke: "重命名")
        if !baseline {
            try require(actions == ["priority:readonly.tex", "entry:loaded.tex", "rename:readonly.tex"],
                        "File actions were missing, duplicated or directed at the wrong row: \(actions)")
        }
        results["rowActivations"] = rowActivations
        results["actions"] = actions
        results["layoutMilliseconds"] = layoutMilliseconds
        results["layoutLiveHeap"] = layoutLiveHeap
        results["visibleControls"] = controls

        return results
    }

    private static func run(_ app: NSApplication, baseline: Bool) async throws -> [String: Any] {
        let size = NSRect(x: 0, y: 0, width: 1040, height: 675)
        let window = TeXeedWindow(contentRect: size, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let workspace = WorkspaceView(frame: size)
        window.contentView = workspace
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        workspace.restoreSidebar(visible: true, width: 250)
        let margin = String(repeating: "阅读长标题和标记 ", count: 10) + "唯一结尾"
        let large = SidebarRow(title: margin, group: "outline", expanded: true)
        let small = SidebarRow(title: "短标题", indent: 1)
        let panel = try unwrap(views(in: workspace).first { $0.accessibilityIdentifier() == "TeXeed.SidebarPanel" },
                               "Missing sidebar panel")
        let table = try unwrap(views(in: panel).compactMap { $0 as? NSTableView }.first, "Missing sidebar table")
        var clicks: [SidebarRow] = []
        workspace.onRow = { clicks.append($0) }

        func point(at row: Int) -> CGPoint {
            table.convert(CGPoint(x: 75, y: table.rect(ofRow: row).midY), to: nil)
        }

        func click(_ type: NSEvent.EventType, row: Int, flags: NSEvent.ModifierFlags = []) throws {
            let event = try unwrap(NSEvent.mouseEvent(with: type, location: point(at: row), modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1), "Missing mouse event")
            app.sendEvent(event)
        }

        func label(at row: Int, title: String) throws -> NSTextField {
            let cell = try unwrap(table.view(atColumn: 0, row: row, makeIfNecessary: true), "Missing sidebar row")
            return try unwrap(views(in: cell).compactMap { $0 as? NSTextField }.first { $0.stringValue == title },
                              "Missing sidebar title")
        }

        func visibleControls() -> Int {
            views(in: panel).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        }

        func visualOffset(_ label: NSTextField) -> Double {
            Double(label.layer?.presentation()?.transform.m41 ?? 0)
        }

        func marqueeCases(_ mode: SidebarMode, modifiers: NSEvent.ModifierFlags = []) async throws -> [String: Any] {
            workspace.changeMode(mode, notify: false)
            workspace.setRows([large, small], empty: "")
            workspace.layoutSubtreeIfNeeded()
            table.layoutSubtreeIfNeeded()
            table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
            try await Task.sleep(for: .milliseconds(35))
            let long = try label(at: 0, title: large.title)
            let short = try label(at: 1, title: small.title)
            let original = try unwrap(long.superview, "Missing initial title container")
            let originalWidth = long.frame.width
            let longWidth = long.intrinsicContentSize.width
            try require(longWidth > originalWidth && short.intrinsicContentSize.width < short.frame.width,
                        "The fixture must contain both clipped and unclipped titles")

            let controls = visibleControls()
            let initialBytes = allocated()
            let beginning = DispatchTime.now().uptimeNanoseconds
            let down: NSEvent.EventType = modifiers.isEmpty ? .rightMouseDown : .leftMouseDown
            let up: NSEvent.EventType = modifiers.isEmpty ? .rightMouseUp : .leftMouseUp
            try click(down, row: 0, flags: modifiers)
            let pressedMS = elapsed(beginning)
            try await Task.sleep(for: .milliseconds(190))
            try require(abs(visualOffset(long)) < 0.5, "The title moved during the initial pause")
            try await Task.sleep(for: .milliseconds(560))
            let offset = visualOffset(long)
            let heldBytes = allocated() - initialBytes
            let held = visibleControls()
            if baseline {
                try require(offset == 0 && long.superview === original, "The baseline unexpectedly reveals a title")
            } else {
                try require(offset < -9 && offset > -33 && long.superview !== original,
                            "The visible title did not slide at the expected rate (offset \(offset))")
                try require(long.superview?.clipsToBounds == true && abs((long.superview?.frame.width ?? 0) - originalWidth) < 0.5,
                            "The moving title did not stay clipped to its original bounds")
            }
            let releasing = DispatchTime.now().uptimeNanoseconds
            // Releasing over another row must restore the pressed row.
            try click(up, row: 1, flags: modifiers)
            let releasedMS = elapsed(releasing)
            try await Task.sleep(for: .milliseconds(45))
            try require(long.superview === original && abs(long.frame.width - originalWidth) < 0.5 && visualOffset(long) == 0,
                        "Releasing the secondary press did not restore ellipsis layout")
            try require(table.selectedRow == 1 && clicks.isEmpty, "Secondary press selected or expanded an outline row")

            let shortParent = short.superview
            try click(down, row: 1, flags: modifiers)
            try require(short.superview === shortParent, "An unclipped title started revealing")
            try click(up, row: 1, flags: modifiers)
            return ["pressMilliseconds": pressedMS, "releaseMilliseconds": releasedMS, "translationAfter750ms": offset,
                    "liveHeapChangeWhileHeld": heldBytes, "liveHeapChangeAfterRelease": allocated() - initialBytes,
                    "visibleControlsBefore": controls, "visibleControlsWhileHeld": held]
        }

        let outline = try await marqueeCases(.outline)
        let bookmarks = try await marqueeCases(.bookmarks, modifiers: .control)

        workspace.changeMode(.labels, notify: false)
        workspace.setRows([large, small], empty: "")
        workspace.layoutSubtreeIfNeeded()
        let normal = try label(at: 0, title: large.title)
        let parent = normal.superview
        try click(.rightMouseDown, row: 0)
        try require(normal.superview === parent, "Label index unexpectedly reveals titles")
        try click(.rightMouseUp, row: 0)

        let adjacent = try adjacentMenus(app, frame: size)
        return ["outlineSecondaryClick": outline, "bookmarkControlClick": bookmarks, "adjacentMenus": adjacent]
    }

    private static func adjacentMenus(_ app: NSApplication, frame: NSRect) throws -> [String: [String]] {
        let window = TeXeedWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let welcome = WelcomeView(frame: frame)
        let path = "/tmp/TeXeed-isolated-context-fixture/main.tex"
        welcome.onRemoveRecents = { _ in }
        welcome.update(recents: [path], dark: true)
        window.contentView = welcome
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        welcome.layoutSubtreeIfNeeded()

        var captured: [[String]] = []
        let monitor = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
            object: nil, queue: nil) { notice in
            MainActor.assumeIsolated {
                guard let menu = notice.object as? NSMenu else { return }
                captured.append(menu.items.map { $0.isSeparatorItem ? "—" : $0.title })
                let dismiss = Timer(timeInterval: 0.04, repeats: false) { _ in
                    MainActor.assumeIsolated { menu.cancelTrackingWithoutAnimation() }
                }
                RunLoop.main.add(dismiss, forMode: .eventTracking)
            }
        }
        defer { NotificationCenter.default.removeObserver(monitor) }

        func click(_ label: String, in content: NSView) throws -> [String] {
            let control = try unwrap(views(in: content).first { $0.accessibilityLabel() == label }, "Missing \(label)")
            let point = control.convert(NSPoint(x: control.bounds.midX, y: control.bounds.midY), to: nil)
            captured.removeAll()
            for type in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
                let event = try unwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1), "Missing native right click")
                app.sendEvent(event)
            }
            return captured.flatMap { $0 }
        }
        let recent = try click("打开项目：\(path)", in: welcome)
        let selection = try click("选择记录：\(path)", in: welcome)
        try require(recent.isEmpty && selection.isEmpty, "Welcome recents unexpectedly opened a context menu")

        let pane = AIWorkspaceView(frame: frame)
        let fixture = """
        {"activeConversationId":"context","conversations":[{"id":"context","title":"合成测试","draft":"测试输入文字",
        "turns":[],"permission":"readOnly","references":[],"attachments":[],"children":[]}]}
        """
        pane.show(try JSONDecoder().decode(AINotebook.self, from: Data(fixture.utf8)))
        window.contentView = pane
        pane.layoutSubtreeIfNeeded()
        let plus = try click("添加附件", in: pane)
        let permission = try click("会话权限", in: pane)
        try require(permission.isEmpty, "AI permission button unexpectedly opened a right-click menu")
        try require(plus == ["上传文件", "引用文件", "引用文件夹", "—", "添加圈点说明", "全选圈点", "清理已完成圈点", "—", "刷新模型", "AI 设置"],
                    "Unexpected AI plus menu: \(plus)")
        return ["welcomeRecent": recent, "welcomeCheckbox": selection, "aiPlus": plus, "aiPermission": permission]
    }

    private static func views(in view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(views(in:))
    }

    private static func allocated() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return stats.size_in_use
    }

    private static func elapsed(_ start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw Failure(message) }
    }

    private static func unwrap<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }
}
