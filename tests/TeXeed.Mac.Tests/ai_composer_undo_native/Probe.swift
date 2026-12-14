import AppKit
import Darwin

@MainActor private final class ProbeApplication: NSApplication {
    weak var testingKeyWindow: NSWindow?
    override var keyWindow: NSWindow? { testingKeyWindow ?? super.keyWindow }
    override var mainWindow: NSWindow? { testingKeyWindow ?? super.mainWindow }
}

@MainActor private final class ProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum Probe {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func main() {
        let app = ProbeApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else { exit(2) }
        Task {
            do {
                let result = try await run(app)
                let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch {
                fputs("\(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    private static func run(_ app: NSApplication) async throws -> [String: Any] {
        let root = CommandLine.arguments[1]
        let index = URL(fileURLWithPath: CommandLine.arguments[2])
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let window = ProbeWindow(contentRect: NSRect(x: -4200, y: 24, width: 1120, height: 760),
            styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.isReleasedWhenClosed = false
        (app as? ProbeApplication)?.testingKeyWindow = window
        try check(app.keyWindow === window, "Hidden key window missing")
        let delegate = AppDelegate(window: window)
        delegate.configureAIComposerProbeMenu()
        let host = try require(window.contentView, "Missing AppKit content view")
        let leftPane = AIWorkspaceView(frame: NSRect(x: 0, y: 0, width: 620, height: 760))
        let rightPane = AIWorkspaceView(frame: NSRect(x: 620, y: 0, width: 500, height: 760))
        host.addSubview(leftPane)
        host.addSubview(rightPane)
        window.orderBack(nil)
        window.setContentSize(NSSize(width: 1120, height: 760))
        host.layoutSubtreeIfNeeded()
        let first = AIWorkspaceController(view: leftPane, window: window)
        let second = AIWorkspaceController(view: rightPane, window: window)
        first.onOpenConversation = { _, _, _, _ in }
        second.onOpenConversation = { _, _, _, _ in }
        first.show(root: root, selecting: "conversation-a")
        second.show(root: root, selecting: "conversation-b")
        defer { first.close(); second.close(); window.close() }
        let left = try require(views(leftPane).compactMap { $0 as? AIComposer }.first, "Left native AI composer missing")
        let right = try require(views(rightPane).compactMap { $0 as? AIComposer }.first, "Right native AI composer missing")
        let contexts = [left, right]
        let edit = try require(app.mainMenu?.item(withTitle: "编辑")?.submenu, "Missing product Edit menu")
        let undo = try require(edit.item(withTitle: "撤销"), "Missing product Undo item")
        let redo = try require(edit.item(withTitle: "重做"), "Missing product Redo item")
        let undoKey = try key(6, .maskCommand)
        let redoKey = try key(6, [.maskCommand, .maskShift])
        try await until("loaded both drafts") { left.string == "左栏原稿" && right.string == "右栏原稿" }

        func disk() throws -> [String: String] {
            let json = try require(try JSONSerialization.jsonObject(with: Data(contentsOf: index)) as? [String: Any], "Missing notebook")
            let entries = try require(json["Conversations"] as? [[String: Any]], "Missing conversations")
            return Dictionary(uniqueKeysWithValues: try entries.map { entry in
                (try require(entry["Id"] as? String, "Missing id"), try require(entry["Draft"] as? String, "Missing draft"))
            })
        }
        func target(_ item: NSMenuItem) -> String {
            guard let action = item.action else { return "none" }
            let responder = app.target(forAction: action, to: item.target, from: item) as AnyObject?
            if responder === left { return "left" }
            if responder === right { return "right" }
            if responder === window { return "window" }
            return responder.map { String(describing: type(of: $0)) } ?? "none"
        }
        func snapshot(_ phase: String) throws -> [String: Any] {
            edit.update()
            return ["phase": phase, "left": left.string, "right": right.string, "disk": try disk(),
                    "leftCaret": left.selectedRange().location, "rightCaret": right.selectedRange().location,
                    "focus": window.firstResponder === left ? "left" : window.firstResponder === right ? "right" : "other",
                    "leftCanUndo": left.undoManager?.canUndo ?? false, "rightCanUndo": right.undoManager?.canUndo ?? false,
                    "leftCanRedo": left.undoManager?.canRedo ?? false, "rightCanRedo": right.undoManager?.canRedo ?? false,
                    "undoEnabled": undo.isEnabled, "redoEnabled": redo.isEnabled,
                    "undoTarget": target(undo), "redoTarget": target(redo)]
        }
        func write(letters: String, to editor: AIComposer, expecting text: String) async throws {
            try check(window.makeFirstResponder(editor), "Could not focus the real composer")
            editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
            for letter in letters {
                editor.insertText(String(letter), replacementRange: editor.selectedRange())
                await Task.yield()
            }
            try check(editor.string == text, "AppKit composer did not accept native text insertion: \(editor.string)")
        }
        func dispatch(_ event: NSEvent) -> Bool {
            let handled = app.mainMenu?.performKeyEquivalent(with: event) == true
            if !handled { window.sendEvent(event) }
            return handled
        }
        if let input = ProcessInfo.processInfo.environment["TEXEED_WORD_CASES"] {
            window.setContentSize(NSSize(width:1120,height:727))
            leftPane.frame = NSRect(x:0,y:0,width:560,height:727)
            rightPane.frame = NSRect(x:560,y:0,width:560,height:727)
            host.layoutSubtreeIfNeeded()
            struct Scenario: Decodable {
                let name, text: String
                let start, length: Int
                let keys: [String]
                let offsets: [CGFloat]?
                let initialY: CGFloat?
            }
            let cases = try JSONDecoder().decode([Scenario].self, from: Data(contentsOf: URL(fileURLWithPath:input)))
            let codes: [String:(CGKeyCode,String)] = ["Home":(115,"\u{f729}"),"Left":(123,"\u{f702}"),"Right":(124,"\u{f703}"),
                "Up":(126,"\u{f700}"),"Down":(125,"\u{f701}"),
                "Backspace":(51,"\u{7f}"),"Delete":(117,"\u{f728}"),"Undo":(6,"z")]
            var results = [String:Any]()
            try check(window.makeFirstResponder(left), "Cannot focus left")
            for scenario in cases {
                if scenario.name == "scrollTall" {
                    let handle = try require(views(leftPane).compactMap { $0 as? AIComposerResizeHandle }.first, "Resize")
                    handle.onDrag?(40)
                    host.layoutSubtreeIfNeeded()
                }
                left.insertText(scenario.text, replacementRange:NSRange(location:0,length:left.string.utf16.count))
                try await Task.sleep(for:.milliseconds(100))
                let inserted = left.string
                // Compare navigation on identical source even when an older editor
                // replaced punctuation during insertion. Keep the original observation.
                if inserted != scenario.text && CommandLine.arguments.contains("--baseline") {
                    left.textStorage?.replaceCharacters(in:NSRange(location:0,length:inserted.utf16.count), with:scenario.text)
                    left.didChangeText()
                }
                try check(left.string == scenario.text, "Substituted text: \(inserted)")
                try await until("Saved initial text: " + scenario.name) { (try? disk()["conversation-a"]) == scenario.text }
                left.resetDraftUndo()
                left.setSelectedRange(NSRange(location:scenario.start, length:scenario.length))
                if let y = scenario.initialY, let scroll = left.enclosingScrollView {
                    scroll.contentView.setBoundsOrigin(NSPoint(x: 0, y: y))
                    scroll.reflectScrolledClipView(scroll.contentView)
                    try check(abs(left.visibleRect.minY - y) <= 0.251, "Initial offset: \(scenario.name)")
                }
                let events = try scenario.keys.map { key in
                    let extend = key.hasPrefix("Shift+")
                    let (code, text) = try require(codes[String(key.split(separator:"+").last!)], "Unexpected word key")
                    return try require(NSEvent.keyEvent(with:.keyDown,location:.zero,
                        modifierFlags:extend ? [.control,.shift] : .control,
                        timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,
                        characters:text,charactersIgnoringModifiers:text,isARepeat:false,keyCode:code),"Word key")
                }
                var steps = [[Any]]()
                var offsets = [CGFloat]()
                var sync = 0.0
                let before = heapBytes(), start = DispatchTime.now().uptimeNanoseconds
                for event in events {
                    let dispatchStart = DispatchTime.now().uptimeNanoseconds
                    _ = dispatch(event)
                    sync += Double(DispatchTime.now().uptimeNanoseconds - dispatchStart)/1e6
                    let range = left.selectedRange()
                    steps.append([range.location, range.length, left.string])
                    try await Task.sleep(for:.milliseconds(8))
                    if scenario.offsets != nil {
                        if !CommandLine.arguments.contains("--formal") { try await Task.sleep(for:.milliseconds(120)) }
                        offsets.append(left.visibleRect.minY)
                    }
                }
                if scenario.keys.contains("Undo") || scenario.keys.contains("Backspace") || scenario.keys.contains("Delete") {
                    try await Task.sleep(for:.milliseconds(380))
                    try await until("Word edit saved: " + scenario.name) {
                        (try? disk()["conversation-a"]) == left.string
                    }
                }
                host.layoutSubtreeIfNeeded()
                let elapsed = Double(DispatchTime.now().uptimeNanoseconds-start)/1e6
                let bytes = heapBytes()-before
                let visible = views(host).filter {
                    ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
                }.count
                let saved = try disk()
                try check(saved["conversation-b"] == "右栏原稿" && right.string == "右栏原稿", "Other draft changed")
                try check(window.firstResponder === left, "Lost focus")
                results[scenario.name] = ["offsets":offsets, "inserted":inserted, "steps":steps, "saved":saved["conversation-a"] ?? "",
                                          "metrics":[sync,elapsed,Double(bytes),Double(visible)]] as [String:Any]
            }
            return results
        }
        if CommandLine.arguments.contains("--navigation") {
            window.setContentSize(NSSize(width:1120, height:727))
            leftPane.frame = NSRect(x:0, y:0, width:560, height:727)
            rightPane.frame = NSRect(x:560, y:0, width:560, height:727)
            host.layoutSubtreeIfNeeded()
            try await write(letters:"甲", to:left, expecting:"左栏原稿甲")
            try await write(letters:"乙", to:right, expecting:"右栏原稿乙")
            try await until("two drafts saved") {
                guard let drafts = try? disk() else { return false }
                return drafts["conversation-a"] == "左栏原稿甲" && drafts["conversation-b"] == "右栏原稿乙"
            }
            try check(window.makeFirstResponder(left), "Cannot focus left")
            left.setSelectedRange(NSRange(location:5,length:0))
            let scroll = try require(left.enclosingScrollView, "composer scroll view")
            let layout = try require(left.layoutManager, "composer layout")
            let container = try require(left.textContainer, "composer container")
            var rows = [[String:Any]]()
            // Compare the same AppKit work on an older build that ignores the Windows keys.
            let settleMilliseconds = CommandLine.arguments.contains("--formal") ? 80 : 540
            let direct = CommandLine.arguments.contains("--attribution") && CommandLine.arguments.contains("--baseline")
            func action(_ label:String, _ code:CGKeyCode, _ flags:NSEvent.ModifierFlags = []) async throws {
                let characters: [CGKeyCode:String] = [0:"a",6:"z",16:"y",125:"\u{f701}",116:"\u{f72c}",121:"\u{f72d}",115:"\u{f729}",119:"\u{f72b}",123:"\u{f702}",124:"\u{f703}"]
                let text = try require(characters[code], "Unknown test key")
                let event = try require(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,
                    timestamp: ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,
                    characters:text,charactersIgnoringModifiers:text,isARepeat:false,keyCode:code),"Key event")
                let before = heapBytes(), start = DispatchTime.now().uptimeNanoseconds
                if direct {
                    switch label {
                    case "undo": left.undoManager?.undo()
                    case "redo": left.undoManager?.redo()
                    case "select", "all": left.selectAll(nil)
                    case "home", "wrapHome": left.moveToBeginningOfLine(nil)
                    case "extendEnd", "wrapEnd": left.moveToEndOfLineAndModifySelection(nil)
                    case "start": left.moveToBeginningOfDocument(nil)
                    case "extendAll": left.moveToEndOfDocumentAndModifySelection(nil)
                    case "end": left.moveToEndOfDocument(nil)
                    default: _ = dispatch(event)
                    }
                } else {
                    _ = dispatch(event)
                }
                let sync = DispatchTime.now().uptimeNanoseconds
                try await Task.sleep(for:.milliseconds(settleMilliseconds))
                if label == "undo" || label == "redo" {
                    try await until("left draft saved") { (try? disk()["conversation-a"]) == left.string }
                }
                host.layoutSubtreeIfNeeded()
                layout.ensureLayout(for:container)
                let elapsed = Double(DispatchTime.now().uptimeNanoseconds-start)/1e6
                let bytes = heapBytes()-before
                var lines = [[CGFloat]]()
                layout.enumerateLineFragments(forGlyphRange:NSRange(location:0,length:layout.numberOfGlyphs)) { rect, _, _, glyphs, _ in
                    let r = layout.characterRange(forGlyphRange:glyphs,actualGlyphRange:nil)
                    lines.append([CGFloat(r.location),CGFloat(r.length),rect.minY,rect.height])
                }
                let clip = scroll.contentView.bounds
                var row: [String:Any] = ["key":label, "range":[left.selectedRange().location,left.selectedRange().length],
                    "textWidth":container.containerSize.width - 2 * container.lineFragmentPadding,
                    "clip":[clip.minY,clip.width,clip.height], "lines":lines, "focus":window.firstResponder === left,
                    "metrics":[Double(sync-start)/1e6,elapsed,Double(bytes),Double(views(host).filter {
                        ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
                    }.count)]]
                try check(right.string == "右栏原稿乙" && right.selectedRange() == NSRange(location:5, length:0),
                          "Navigation changed the other draft or selection")
                row["scale"] = window.backingScaleFactor
                row["baseline"] = layout.location(forGlyphAt:0).y + left.textContainerOrigin.y
                row["font"] = left.font?.fontName
                if rows.count < 3 { row["drafts"] = [left.string,right.string] }
                rows.append(row)
            }
            try await action("undo",6,.control)
            try await action("redo",16,.control)
            try await action("select",0,.control)
            func replace(_ text:String) async throws {
                left.insertText(text, replacementRange:NSRange(location:0,length:left.string.utf16.count))
                try await until("saved replacement") { (try? disk()["conversation-a"]) == text }
                try await Task.sleep(for:.milliseconds(90))
            }
            try await replace((1...12).map { String(format:"第%02d行 abc",$0) }.joined(separator:"\n"))
            try await action("home",115)
            try await action("extendEnd",119,.shift)
            try await action("start",115,.control)
            try await action("extendAll",119,[.control,.shift])
            try await action("left",123)
            try await action("end",119,.control)
            try await action("all",0,.control)
            try await action("right",124)
            let handle = try require(views(leftPane).compactMap { $0 as? AIComposerResizeHandle }.first, "Draft resize")
            func pages(_ prefix: String) async throws {
                try await action(prefix + "docStart",115,.control)
                try await action(prefix + "docEnd",119,.control)
                try await action(prefix + "docStartAgain",115,.control)
                try await action(prefix + "pageUp",116)
                try await action(prefix + "pageDown",121)
                try await action(prefix + "extendPageDown",121,.shift)
                try await action(prefix + "extendStart",115,[.control,.shift])
                try await action(prefix + "last",119,.control)
                try await action(prefix + "pageBack",116)
                try await action(prefix + "extendPageBack",116,.shift)
                try await action(prefix + "reverseEnd",119,[.control,.shift])
                try await action(prefix + "finishPage",121)
            }
            try await pages("")
            handle.onDrag?(10)
            host.layoutSubtreeIfNeeded()
            try await pages("tall-")
            handle.onDrag?(-10)
            host.layoutSubtreeIfNeeded()
            try await replace(String(repeating:"0123456789",count:16))
            try await action("wrapHome",115)
            try await action("wrapEnd",119,.shift)
            try check((try? disk()["conversation-b"]) == "右栏原稿乙", "Right draft was mutated")
            var wrap: [[CGFloat]] = []
            for digits in [160, 320] {
                if digits == 320 { try await replace(String(repeating:"0123456789", count:32)) }
                for width in 560...568 {
                    leftPane.setFrameSize(NSSize(width:width, height:727))
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(50))
                    layout.ensureLayout(for:container)
                    var glyphs = NSRange()
                    let fragment = layout.lineFragmentUsedRect(forGlyphAt:0, effectiveRange:&glyphs)
                    let line = layout.characterRange(forGlyphRange:glyphs, actualGlyphRange:nil)
                    let start = left.convert(left.textContainerOrigin, to:leftPane).x
                    wrap.append([CGFloat(digits),CGFloat(width),CGFloat(line.length),
                                 start + layout.location(forGlyphAt:0).x,
                                 start + fragment.maxX - container.lineFragmentPadding,
                                 container.containerSize.width - 2 * container.lineFragmentPadding])
                }
            }
            let navigation = rows
            rows = []
            leftPane.setFrameSize(NSSize(width:560, height:727))
            host.layoutSubtreeIfNeeded()
            let mixed = (1...12).map { [4, 10].contains($0) ? "ab" : "0123456789" }.joined(separator:"\n")
            // Establish the preferred visual column with input, as in the WPF fixture.
            func positionCaret(_ index: Int, scrollY: CGFloat = 0) throws {
                for key in 0...index {
                    let text = key == 0 ? "\u{f729}" : "\u{f703}"
                    let event = try require(NSEvent.keyEvent(with:.keyDown,location:.zero,
                        modifierFlags:key == 0 ? .control : [], timestamp:ProcessInfo.processInfo.systemUptime,
                        windowNumber:window.windowNumber,context:nil,characters:text,
                        charactersIgnoringModifiers:text,isARepeat:false,keyCode:key == 0 ? 115 : 124),"Setup event")
                    _ = dispatch(event)
                }
                try check(left.selectedRange() == NSRange(location:index, length:0), "Wrong test column")
                scroll.contentView.scroll(to:NSPoint(x:0, y:scrollY))
            }
            for name in ["short", "soft", "reverse"] {
                let source = name == "soft" ? String(repeating:"0123456789", count:64) : mixed
                try await replace(source)
                try positionCaret(7)
                if name == "reverse" {
                    try await action(name + "-left",123,.shift)
                    try await action(name + "-left2",123,.shift)
                } else {
                    try await action(name + "-page",121)
                    try await action(name + "-page2",121)
                    try await action(name + "-forward",121,.shift)
                    try await action(name + "-back",116,.shift)
                    try await action(name + "-back2",116,.shift)
                }
                try await action(name + "-end",119,.shift)
                try await action(name + "-home",115,.shift)
                try await action(name + "-last",119,[.shift,.control])
                if name != "reverse" { try await action(name + "-first",115,.control) }
                try check(left.string == source, "Selection changed draft content")
            }
            let uniform = Array(repeating:"0123456789", count:12).joined(separator:"\n")
            for (name, position) in [("down",7), ("up",40), ("edge",2), ("inside",1), ("arrow",7)] {
                let source = name == "down" || name == "up" ? uniform : mixed
                try await replace(source)
                try positionCaret(position, scrollY:name == "up" ? 60 : 0)
                switch name {
                case "down", "up":
                    try await action(name + "-page",name == "up" ? 116 : 121,.shift)
                    try await action(name + "-end",119,.shift)
                    try await action(name + "-home",115,.shift)
                    try await action(name + "-end2",119,.shift)
                case "arrow":
                    for i in 1...4 { try await action("arrow-\(i)",125) }
                default:
                    try await action(name + "-page",121)
                    try await action(name + "-page2",121)
                    if name == "edge" { try await action(name + "-back",116) }
                }
                try check(left.string == source, "Navigation changed draft content")
            }
            return ["navigation":navigation, "wrap":wrap, "mixed":rows]
        }
        let baseline = CommandLine.arguments.contains("--baseline")
        let formal = CommandLine.arguments.contains("--formal")
        let attribution = CommandLine.arguments.contains("--attribution")
        func measure(_ event: NSEvent, resultingDraft: String, conversation: String) async throws -> [String: Any] {
            let heapBefore = heapBytes()
            let start = DispatchTime.now().uptimeNanoseconds
            let handled = dispatch(event)
            let dispatched = DispatchTime.now().uptimeNanoseconds
            let dispatchHeap = heapBytes()
            try await until("persisted draft " + resultingDraft) { (try? disk()[conversation]) == resultingDraft }
            let settled = DispatchTime.now().uptimeNanoseconds
            try check(handled, "Edit menu did not consume the Quartz shortcut")
            return ["dispatchMilliseconds": Double(dispatched - start) / 1e6, "settledMilliseconds": Double(settled - start) / 1e6,
                    "netLiveMallocBytes": heapBytes() - heapBefore, "netLiveMallocBytesAtDispatch": dispatchHeap - heapBefore,
                    "visibleControls": views(host).filter {
                        ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
                    }.count]
        }

        try check(window.makeFirstResponder(left), "Could not focus initial left")
        var snapshots = [try snapshot("loaded")]
        try await write(letters: "ab", to: left, expecting: "左栏原稿ab")
        try await until("left saved") { (try? disk()["conversation-a"]) == "左栏原稿ab" }
        snapshots.append(try snapshot("left-typed"))
        try await write(letters: "xy", to: right, expecting: "右栏原稿xy")
        try await until("right saved") { (try? disk()["conversation-b"]) == "右栏原稿xy" }
        let undoEditor = attribution ? right : left
        try check(window.makeFirstResponder(undoEditor), "Could not focus the target for Undo")
        snapshots.append(try snapshot("both-typed"))
        let changesRight = baseline || attribution
        let changedID = changesRight ? "conversation-b" : "conversation-a"
        let beforeUndo = changesRight ? "右栏原稿" : "左栏原稿"
        let beforeRedo = changesRight ? "右栏原稿xy" : "左栏原稿ab"
        let undoMetrics = try await measure(undoKey, resultingDraft: beforeUndo, conversation: changedID)
        snapshots.append(try snapshot("quartz-command-z"))
        try check(window.firstResponder === undoEditor && left.string == (changesRight ? "左栏原稿ab" : beforeUndo) &&
                  right.string == (changesRight ? beforeUndo : "右栏原稿xy"),
                  "Undo changed the wrong draft or stole focus")
        let redoMetrics = try await measure(redoKey, resultingDraft: beforeRedo, conversation: changedID)
        snapshots.append(try snapshot("quartz-shift-command-z"))
        try check(window.firstResponder === undoEditor && left.string == "左栏原稿ab" && right.string == "右栏原稿xy",
                  "Redo did not restore both drafts or stole focus")
        try check(front == NSWorkspace.shared.frontmostApplication?.processIdentifier, "Foreground app changed")
        if formal { return ["undo": undoMetrics, "redo": redoMetrics] }

        // Query the real composer right-click menu locally; avoid tracking a popup or touching the clipboard.
        var contextResults: [[String: Any]] = []
        for (name, editor) in zip(["left", "right"], contexts) {
            let other = editor === left ? right : left
            try check(window.makeFirstResponder(other), "Could not focus other pane for context target check")
            editor.setSelectedRange(NSRange(location: 0, length: 2))
            let rect = editor.firstRect(forCharacterRange: NSRange(location: 0, length: 1), actualRange: nil)
            let point = window.convertPoint(fromScreen: NSPoint(x: rect.midX, y: rect.midY))
            let hit = host.hitTest(host.superview?.convert(point, from: nil) ?? point)
            let rightClick = try require(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1), "Missing context event")
            let menu = try require(editor.menu(for: rightClick), "Missing composer-specific context menu")
            try check(menu.items.map(\.title) == ["剪切", "复制", "粘贴"] &&
                      menu.items.allSatisfy { $0.target === editor } &&
                      menu.items.prefix(2).allSatisfy(\.isEnabled), "Composer context menu changed")
            contextResults.append(["pane": name, "hitComposer": hit === editor, "selectionLength": editor.selectedRange().length,
                                   "focusOther": window.firstResponder === other,
                                   "items": menu.items.map { ["title": $0.title, "enabled": $0.isEnabled,
                                                               "targetsClickedEditor": $0.target === editor] }])
        }

        let leftManager = try require(left.undoManager, "Missing left text view undo manager")
        let rightManager = try require(right.undoManager, "Missing right text view undo manager")
        let windowManager = try require(window.undoManager, "Missing window undo manager")
        try check((leftManager === rightManager) == baseline && (windowManager === leftManager) == baseline,
                  "The two composers' undo managers are unexpectedly scoped")
        if !baseline {
            try check(window.makeFirstResponder(right), "Could not focus right for its undo")
            edit.update()
            try check(undo.isEnabled && target(undo) == "right", "Native Edit menu did not target the right draft")
            _ = try await measure(undoKey, resultingDraft: "右栏原稿", conversation: "conversation-b")
            snapshots.append(try snapshot("quartz-right-undo"))
            try check(window.firstResponder === right && left.string == "左栏原稿ab" && right.string == "右栏原稿",
                      "Right undo modified the left draft or stole focus")
            _ = try await measure(redoKey, resultingDraft: "右栏原稿xy", conversation: "conversation-b")
            snapshots.append(try snapshot("quartz-right-redo"))
            try check(window.firstResponder === right && left.string == "左栏原稿ab" && right.string == "右栏原稿xy",
                      "Right redo modified the left draft or stole focus")

            let send = try require(views(leftPane).compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "发送" },
                                   "Missing native Send control")
            try check(window.makeFirstResponder(left) && send.isEnabled && leftManager.canUndo, "Nothing ready for a real send")
            send.performClick(nil)
            let sendReceipt = index.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("loopback-received")
            try await until("accepted turn cleared only the sent draft") {
                left.string.isEmpty && (try? disk()["conversation-a"]) == "" &&
                FileManager.default.fileExists(atPath: sendReceipt.path)
            }
            try check(window.makeFirstResponder(left), "Could not focus the cleared left draft")
            edit.update()
            try check(!undo.isEnabled && !redo.isEnabled && !leftManager.canUndo && !leftManager.canRedo,
                      "The durable send left old unsent text in undo")
            _ = dispatch(undoKey)
            try check(left.string.isEmpty && right.string == "右栏原稿xy" && rightManager.canUndo,
                      "Undo after Send revived the sent draft or changed the other pane")
            snapshots.append(try snapshot("accepted-send-kept-other-history"))

            try await write(letters: "ab", to: left, expecting: "ab")
            try await until("next independent draft saved") { (try? disk()["conversation-a"]) == "ab" }
            try check(leftManager.canUndo, "A new draft did not get an undo step")
            first.show(root: root, selecting: "conversation-c")
            try await until("same-text conversation loaded") {
                first.currentConversationID == "conversation-c" && left.isEditable && left.string == "ab"
            }
            try check(window.makeFirstResponder(left), "Could not focus the newly loaded conversation")
            edit.update()
            try check(!undo.isEnabled && !redo.isEnabled && rightManager.canUndo,
                      "Switching the left conversation carried another draft's history")
            _ = dispatch(undoKey)
            let persisted = try disk()
            try check(left.string == "ab" && persisted["conversation-c"] == "ab",
                      "Undo after changing conversation modified its loaded draft")
            snapshots.append(try snapshot("same-text-conversation-switch"))

            second.close()
            second.show(root: root, selecting: "conversation-b")
            try await until("right persisted draft reopened") {
                right.isEditable && right.string == "右栏原稿xy"
            }
            snapshots.append(try snapshot("right-reopened"))
        }

        try check(contextResults.allSatisfy { $0["hitComposer"] as? Bool == true &&
                  $0["focusOther"] as? Bool == true && $0["selectionLength"] as? Int == 2 },
                  "The right-click menu no longer targets the clicked input")
        try check(front == NSWorkspace.shared.frontmostApplication?.processIdentifier, "Foreground app changed")
        return ["frontmostAppUnchanged": true, "sharedTextManagers": leftManager === rightManager,
                "leftUsesWindowManager": leftManager === windowManager, "rightUsesWindowManager": rightManager === windowManager,
                "undoEvent": [undoKey.characters ?? "", undoKey.charactersIgnoringModifiers ?? ""],
                "redoEvent": [redoKey.characters ?? "", redoKey.charactersIgnoringModifiers ?? ""],
                "snapshots": snapshots, "contextMenus": contextResults]
    }

    private static func heapBytes() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return Int(statistics.size_in_use)
    }

    private static func key(_ code: CGKeyCode, _ modifiers: CGEventFlags = []) throws -> NSEvent {
        let physical = try require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true), "Missing Quartz key")
        physical.flags = modifiers
        return try require(NSEvent(cgEvent: physical), "Could not convert Quartz key to AppKit")
    }

    private static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    private static func check(_ condition: Bool, _ reason: String) throws {
        guard condition else { throw Failure(errorDescription: reason) }
    }

    private static func require<T>(_ value: T?, _ reason: String) throws -> T {
        guard let value else { throw Failure(errorDescription: reason) }
        return value
    }

    private static func until(_ reason: String, _ condition: () -> Bool) async throws {
        for _ in 0..<160 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(30))
        }
        throw Failure(errorDescription: "Timed out: \(reason)")
    }
}
