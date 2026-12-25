import AppKit

@MainActor private final class HiddenRevisionWindow: TeXeedWindow {
    private var currentSheet: (NSWindow, ((NSApplication.ModalResponse) -> Void)?)?
    override var attachedSheet: NSWindow? { currentSheet?.0 }
    override func beginSheet(_ sheetWindow: NSWindow, completionHandler: ((NSApplication.ModalResponse) -> Void)? = nil) {
        currentSheet = (sheetWindow, completionHandler)
    }
    override func endSheet(_ sheetWindow: NSWindow, returnCode: NSApplication.ModalResponse) {
        guard currentSheet?.0 === sheetWindow else { return }
        let completion = currentSheet?.1
        currentSheet = nil
        completion?(returnCode)
    }
    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {}
}

@main @MainActor private enum Probe {
    private struct Failure: LocalizedError { let errorDescription: String?; init(_ text: String) { errorDescription = text } }
    private static let instruction = "请改写第 1 轮：把约定改为 x=2，并同步确实沿用了这个定义的结论。"
    private static let original = "因此约定 $x=1$。"
    private static let latest = "因此约定 $x=2$。"

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do {
                let result = try await run()
                let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(1)
            }
        }
        app.run()
    }

    private static func run() async throws -> [String: Any] {
        let args = CommandLine.arguments
        let root = args[1], phase = args[2], childID = args[3]
        let before = args.contains("--before")
        let reopen = args.contains("--reopen")
        let legacyReceipt = args.contains("--legacy-receipt")
        let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let kumaPane = phase == "viewport" && ProcessInfo.processInfo.environment["TEXEED_REVISION_KUMA_PANE"] == "1"
        let size = kumaPane ? NSSize(width: 876, height: 727) : NSSize(width: 970, height: reopen ? 350 : 710)
        let window = HiddenRevisionWindow(contentRect: NSRect(origin: NSPoint(x: -4500, y: 50), size: size),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let pane = AIWorkspaceView(frame: window.contentView!.bounds)
        if ProcessInfo.processInfo.environment["TEXEED_APPROVAL_LIGHT"] == "1" { pane.applyTheme(dark: false) }
        window.contentView = pane
        let controller = AIWorkspaceController(view: pane, window: window)
        if phase == "annotation" { controller.onOpenConversation = { _, _, _, _ in } }
        controller.show(root: root, selecting: phase == "annotation" ? "root" : nil)
        let reader = try require(views(pane).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "AI 回答阅读区" }, "Reader missing")
        let composer = try require(views(pane).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "AI 对话输入" }, "Composer missing")
        func texts(_ view: NSView) -> [String] {
            views(view).compactMap { ($0 as? NSTextField)?.stringValue ?? $0.accessibilityValue() as? String }
        }
        func button(_ label: String, in view: NSView) -> NSButton? {
            views(view).compactMap { $0 as? NSButton }.first { !$0.isHiddenOrHasHiddenAncestor &&
                ($0.title == label || $0.accessibilityLabel() == label || $0.toolTip == label) }
        }
        func checkBook() async throws {
            let snapshot: AINotebook = try await Bridge.required({ var r = BridgeRequest("aiNotebook"); r.root = root; return r }())
            let parent = try require(snapshot.conversations.first { $0.id == "root" }, "Parent missing")
            let child = try require(snapshot.conversations.first { $0.id == childID }, "Child missing")
            let revised = phase == "annotation" ? #"$$x=2\label{a}\tag{1}$$"# : latest
            try check(parent.turns.count == (phase == "annotation" && !legacyReceipt ? 4 : 3) && parent.turns[0].answer.contains(revised) &&
                      (phase == "viewport" ? parent.turns[2].answer.contains("无关答复的第 32 段。") : parent.turns[2].answer == "独立结论保持原样。"),
                      "Unexpected primary, unrelated answer or extra turns")
            let expected = !before && ["full", "ask", "draft", "feedback", "direction", "viewport", "annotation"].contains(phase) ? latest : original
            try check(parent.turns[1].answer.contains(expected) && parent.turns[1].answer.contains(#"\eqref{1:a}"#), "Dependent conclusion or cross-turn reference changed unexpectedly")
            try check(child.branchAnchor?.previewSource == "x=1" && child.draft == "保留子会话草稿",
                      "Child source snapshot or draft changed")
            if phase == "annotation" && !legacyReceipt {
                let receipt = try require(parent.turns.last, "Sent receipt missing")
                try check(receipt.references.count == 2 && receipt.answer.contains("这句正文限定了约定的适用范围。") &&
                          receipt.answer.contains(#"\eqref{1:a}"#), "Sent receipt lost its references or outcome")
            }
        }
        func followLink(_ prefix: String) throws {
            let storage = try require(reader.textStorage, "Reader storage missing")
            var destination: (String, NSRange)?
            storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
                if let value = value as? String, value.hasPrefix(prefix) { destination = (value, range); stop.pointee = true }
            }
            let (link, range) = try require(destination, "Expected reader link \(prefix)")
            reader.scrollRangeToVisible(range)
            try check(pane.textView(reader, clickedOnLink: link, at: range.location), "Could not follow reader link")
        }
        if reopen {
            try await until("persisted parent rendered") { reader.string.contains("独立结论保持原样") }
            try await checkBook()
            if phase == "annotation" {
                var request = BridgeRequest("aiNotebook")
                request.root = root
                let notebook: AINotebook = try await Bridge.required(request)
                let id = try require(notebook.conversations.first { $0.id == "root" }?.turns.last?.id, "Reopened receipt missing")
                try check(composer.string == "等待改稿时接着写的草稿。" && reader.string.contains("原文已更新"),
                          "Reopened receipt lost its marker or the new draft")
                try followLink("texeed-reference:\(id):0")
                try await until("the first reference returns to the latest display formula") {
                    guard let storage = reader.textStorage else { return false }
                    var visible = false
                    storage.enumerateAttribute(.texeedFormulaGroup, in: NSRange(location: 0, length: storage.length)) { item, range, stop in
                        guard let formula = item as? AIFormulaGroup, formula.specification.source == "x=2", formula.specification.display else { return }
                        let screen = reader.firstRect(forCharacterRange: range, actualRange: nil)
                        let local = reader.convert(window.convertFromScreen(screen), from: nil)
                        if reader.visibleRect.intersects(local) { visible = true; stop.pointee = true }
                    }
                    return visible
                }
                try followLink("texeed-reference:\(id):1")
                try await until("the second reference returns to the original prose") {
                    let position = (reader.string as NSString).range(of: "因此约定")
                    guard position.location != NSNotFound else { return false }
                    let screen = reader.firstRect(forCharacterRange: position, actualRange: nil)
                    let local = reader.convert(window.convertFromScreen(screen), from: nil)
                    return reader.visibleRect.intersects(local)
                }
                return ["reopenedReceiptAndBothReferences": true]
            }
            // The standalone controller swaps conversations in one reader. The
            // separate-pane regression covers preserving a pre-existing selection.
            reader.setSelectedRange(NSRange(location: 0, length: 0))
            try followLink("texeed-branch:")
            func returnButton() -> NSButton? {
                views(pane).compactMap { $0 as? NSButton }.first {
                    $0.accessibilityIdentifier() == "TeXeed.AI.DraftOrigin.Return" && !$0.isHiddenOrHasHiddenAncestor
                }
            }
            try await until("original formula preview and branch draft reopened") { returnButton() != nil && composer.string == "保留子会话草稿" }
            let originStart = ContinuousClock.now
            let originHeap = heap()
            let recordOrigin = ProcessInfo.processInfo.environment["TEXEED_RECORD_REVISED_BRANCH_RETURN"] == "1"
            try require(returnButton(), "No real return-to-source button").performClick(nil)
            var readingState = ""
            var originGeometry: [String: Any] = [:]
            do {
                try await until("branch reveals the latest source formula") {
                    guard controller.currentConversationID == "root", reader.string.contains("独立结论保持原样"),
                          let storage = reader.textStorage, let port = reader.enclosingScrollView else { return false }
                    var source: NSRange?
                    var formulas: [String] = []
                    storage.enumerateAttribute(.texeedFormulaGroup, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
                        guard let group = value as? AIFormulaGroup else { return }
                        formulas.append(group.specification.source)
                        if group.specification.display && group.specification.source == "x=2" && group.isResolved {
                            source = range
                            stop.pointee = true
                        }
                    }
                    readingState = "formulae \(formulas)"
                    guard let source else { return false }
                    var savedLink: NSRange?
                    storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
                        if value as? String == "texeed-branch:" + childID { savedLink = range; stop.pointee = true }
                    }
                    guard let savedLink else { return false }
                    let local = reader.convert(window.convertFromScreen(reader.firstRect(forCharacterRange: source, actualRange: nil)), from: nil)
                    let link = reader.convert(window.convertFromScreen(reader.firstRect(forCharacterRange: savedLink, actualRange: nil)), from: nil)
                    let height = port.contentSize.height
                    let expected = max(0, min((before ? local.midY : link.minY) - height / 2, reader.bounds.height - height))
                    let selection = reader.selectedRange()
                    let delta = port.contentView.bounds.minY - expected
                    readingState += ", formula \(local), link \(link), clip \(port.contentView.bounds), expected Y \(expected), selection \(selection)"
                    originGeometry = ["formulaFromMidline": local.minY - port.documentVisibleRect.midY,
                                      "linkFromMidline": link.minY - port.documentVisibleRect.midY,
                                      "clampedScrollDelta": delta, "selectionLength": selection.length]
                    return reader.visibleRect.intersects(local) && (recordOrigin || abs(delta) < 1) &&
                        (before ? NSIntersectionRange(selection, source).length > 0 : selection.length == 0)
                }
            } catch {
                throw Failure("\(error.localizedDescription); \(readingState)")
            }
            let originElapsed = originStart.duration(to: .now).components
            return ["reopenedLatestPrimaryFromOriginalBranch": true, "foregroundUnchanged": foreground == NSWorkspace.shared.frontmostApplication?.processIdentifier,
                    "originGeometry": originGeometry,
                    "originElapsedMs": Double(originElapsed.seconds) * 1_000 + Double(originElapsed.attoseconds) / 1e15,
                    "originNetHeap": heap() - originHeap, "originVisibleControls": views(pane).filter {
                        $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
                    }.count]
        }

        try await until("initial reading and writer ready") { reader.string.contains("独立结论保持原样") && composer.isEditable }
        _ = window.makeFirstResponder(composer)
        composer.insertText(phase == "annotation" ? "" : instruction, replacementRange: NSRange(location: 0, length: composer.string.utf16.count))
        try await until("native send ready") { button("发送", in: pane)?.isEnabled == true }
        let startHeap = heap()
        let start = DispatchTime.now().uptimeNanoseconds
        try require(button("发送", in: pane), "Native send missing").performClick(nil)
        var waiting: [String: Any] = [:]
        if phase == "annotation" {
            let entered = URL(fileURLWithPath: root).appendingPathComponent("receipt.entered")
            let release = URL(fileURLWithPath: root).appendingPathComponent("receipt.release")
            func bothCommentsVisible() -> Bool {
                reader.string.contains("把这个式子改为 x=2。") && reader.string.contains("只解释这句话，不要修改。")
            }
            try await until("the model receives the request and the live receipt is rendered") {
                FileManager.default.fileExists(atPath: entered.path) && (legacyReceipt || bothCommentsVisible())
            }
            try check(bothCommentsVisible() != legacyReceipt, "Unexpected receipt while waiting")
            waiting = ["receiptVisible": bothCommentsVisible(), "waitingMilliseconds": Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000,
                       "waitingNetHeap": heap() - startHeap, "waitingVisibleControls": views(pane).filter {
                           $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
                       }.count]
            _ = window.makeFirstResponder(composer)
            composer.insertText("等待改稿时接着写的草稿。", replacementRange: NSRange(location: 0, length: composer.string.utf16.count))
            FileManager.default.createFile(atPath: release.path, contents: Data())
        }
        var approvals: [String] = []
        var approvalLayout: [[String: Any]] = []
        var primaryPublished: Double?
        var approvalReady: Double?
        var approvalControls = 0
        let asks = ["ask", "deny", "close", "permission", "version", "feedback", "direction"].contains(phase)
        func key(_ code: UInt16, _ characters: String, flags: NSEvent.ModifierFlags = [],
                 type: NSEvent.EventType = .keyDown, in approval: NSWindow) throws {
            let event = try require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: approval.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code),
                "Could not synthesize approval keyboard input")
            approval.sendEvent(event)
        }
        func approvalWindow() -> NSWindow? {
            window.childWindows?.first { $0.accessibilityIdentifier() == "TeXeed.AI.RevisionApproval" } ?? window.attachedSheet
        }
        func approvalClient(_ approval: NSWindow) throws -> NSView {
            let frame = try require(approval.contentView, "Missing approval frame")
            return views(frame).first { $0.accessibilityIdentifier() == "TeXeed.AI.RevisionApproval.Scroll" } ?? frame
        }
        func recordLayout(_ stage: String, _ approval: NSWindow, screenshot: Bool = false) throws {
            let content = try approvalClient(approval)
            let positions = views(content).compactMap { child -> [String: Any]? in
                let id = child.accessibilityIdentifier()
                let label = (child as? NSButton)?.title ?? (id.hasPrefix("TeXeed.AI.RevisionApproval.") ? id : "")
                guard !child.isHiddenOrHasHiddenAncestor, !label.isEmpty else { return nil }
                let rect = child.convert(child.bounds, to: content)
                return ["label": label, "box": [rect.minX, content.isFlipped ? rect.minY : content.bounds.height-rect.maxY,
                                               rect.width, rect.height]]
            }
            approvalLayout.append(["stage": stage, "size": [content.bounds.width, content.bounds.height],
                                   "windowTop": approval.frame.maxY, "windowLeft": approval.frame.minX, "controls": positions])
            if screenshot, let path = ProcessInfo.processInfo.environment["TEXEED_APPROVAL_CAPTURE_DIR"],
               let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
                content.cacheDisplay(in: content.bounds, to: rep)
                try rep.representation(using: .png, properties: [:])?.write(to:
                    URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent(stage + ".png"))
            }
        }
        func awaitApproval(_ kind: String, replacing old: NSWindow? = nil) async throws -> NSWindow {
            try await until("\(kind) confirmation presented") { approvalWindow().map { $0 !== old } == true }
            let approval = try require(approvalWindow(), "Missing \(kind) approval")
            let content = try approvalClient(approval)
            content.layoutSubtreeIfNeeded()
            if approvalReady == nil {
                approvalReady = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                approvalControls = views(content).count { !$0.isHiddenOrHasHiddenAncestor }
            }
            if approval !== window.attachedSheet {
                let text = kind == "primary" ? "AI 请求把整理稿保存到第 1 轮。" : "AI 请求连带修改第 2 轮。"
                try check(approval.parent === window && approval.title == "允许修改会话正文？" &&
                          texts(content).contains { $0.hasPrefix(text) } &&
                          !(approval.firstResponder is NSButton) && approval.defaultButtonCell == nil,
                          "Wrong owner, question or default authorization")
                try recordLayout(kind, approval)
            }
            return approval
        }
        func click(_ name: String, in approval: NSWindow) throws {
            try require(button(name, in: approvalClient(approval)), "No approval button \(name)").performClick(nil)
        }
        func decide(_ allow: Bool, in approval: NSWindow) throws {
            if approval === window.attachedSheet { window.endSheet(approval, returnCode: allow ? .alertFirstButtonReturn : .alertSecondButtonReturn) }
            else { try click(allow ? "同意修改" : "拒绝", in: approval) }
        }
        func enterOpinion(_ note: String, in approval: NSWindow) throws {
            let content = try approvalClient(approval)
            let isPrimary = note == "主审批意见"
            if isPrimary { try recordLayout("collapsed", approval, screenshot: true) }
            let windowKeys: [(UInt16, String)] = [(36, "\r"), (49, " "), (53, "\u{1b}")]
            for (code, chars) in windowKeys {
                try key(code, chars, in: approval)
                try check(approvalWindow() === approval && !(approval.firstResponder is NSButton),
                          "Unfocused Enter, Space or Escape did something")
            }
            for label in ["查看拟保存的正文", "拒绝", "同意修改", "其他意见"] {
                try key(48, "\t", in: approval)
                try check((approval.firstResponder as? NSButton)?.title == label, "Tab did not focus \(label)")
            }
            try key(48, "\u{19}", flags: .shift, in: approval)
            try check((approval.firstResponder as? NSButton)?.title == "同意修改", "Reverse Tab order differed")
            try key(48, "\t", in: approval)
            try key(48, "\t", in: approval)
            try key(36, "\r", in: approval)
            let preview = try require(views(content).compactMap { $0 as? NSTextView }.first {
                $0.accessibilityIdentifier() == "TeXeed.AI.RevisionApproval.Preview"
            }, "The proposed source does not have a read-only preview")
            try check(!preview.isEditable && preview.string.contains("x=2"), "Wrong proposed source")
            if isPrimary { try recordLayout("expanded", approval, screenshot: true) }
            try key(49, " ", in: approval)
            try check(!preview.isHiddenOrHasHiddenAncestor, "Held Space collapsed the proposed text")
            try key(49, " ", type: .keyUp, in: approval)
            try check(preview.isHiddenOrHasHiddenAncestor, "Space did not collapse the proposed text")
            try key(49, " ", in: approval)
            try key(49, " ", type: .keyUp, in: approval)
            try check(!preview.isHiddenOrHasHiddenAncestor, "Space did not expand the proposed text")
            _ = approval.makeFirstResponder(preview)
            try key(48, "\t", in: approval)
            try check(approval.firstResponder === preview, "Tab left read-only source")
            try click("其他意见", in: approval)
            let text = try require(views(content).compactMap { $0 as? NSTextView }.first {
                $0.accessibilityIdentifier() == "TeXeed.AI.RevisionApproval.Feedback"
            }, "No editable feedback")
            let scroller = try require(text.enclosingScrollView, "Feedback missing nested scroll view")
            try check(approval.firstResponder === text && text.isEditable, "Feedback is not focused")
            try check(abs(scroller.frame.height - 78) < 1, "Empty feedback does not use its 80-point minimum including border")
            try click("提交", in: approval)
            try check(approvalWindow() === approval && approval.firstResponder === text, "Blank submission closed the approval")
            let overflows = Array(repeating: "多行审批意见", count: 18).joined(separator: "\n")
            text.insertText(overflows, replacementRange: text.selectedRange())
            content.layoutSubtreeIfNeeded()
            try check(abs(scroller.frame.height - 158) < 1 && text.frame.height > scroller.contentSize.height,
                      "Feedback does not cap at 160 pt or scroll independently: \(scroller.frame) / \(text.frame)")
            if isPrimary { try recordLayout("feedback-overflow", approval, screenshot: true) }
            text.insertText("", replacementRange: NSRange(location: 0, length: text.string.utf16.count))
            try check(abs(scroller.frame.height - 78) < 1, "Feedback did not shrink after deleting overflow")
            func enter(_ modifiers: NSEvent.ModifierFlags) throws {
                let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: approval.windowNumber,
                    context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36), "No Return event")
                text.keyDown(with: event)
            }
            text.insertText(note, replacementRange: text.selectedRange())
            try enter([])
            text.insertText("换行保留", replacementRange: text.selectedRange())
            try check(text.string == note + "\n换行保留", "Plain Enter did not insert one newline")
            if isPrimary { try recordLayout("feedback-multiline", approval, screenshot: true) }
            try enter(.control)
        }
        func chooseDirection(_ label: String, pendingTurn: String) async throws {
            func prompt() -> NSWindow? {
                window.childWindows?.first { $0.accessibilityIdentifier() == "TeXeed.AI.ProjectDecision" }
            }
            try await until("direction requested for \(pendingTurn)") { prompt() != nil }
            let decision = try require(prompt(), "No decision for a pending revision")
            let pending = try await revision(root, pendingTurn)
            try check(pending.history?.isEmpty != false && approvalWindow() == nil, "A direction was treated as a write approval")
            try click(label, in: decision)
            try await until("direction returned to revision") { prompt() == nil }
        }
        if asks {
            if phase == "direction" {
                try await chooseDirection("改成二", pendingTurn: "a1")
                approvals.append("primary-direction")
            }
            var first = try await awaitApproval("primary")
            if phase == "feedback" || phase == "direction" {
                let previous = first
                try enterOpinion("主审批意见", in: first)
                first = try await awaitApproval("primary", replacing: previous)
                let pending = try await revision(root, "a1")
                try check(pending.history?.isEmpty != false, "Primary feedback authorized a write")
                approvals.append("primary-feedback")
            }
            approvals.append("primary")
            try decide(true, in: first)
            if phase == "direction" {
                try await chooseDirection("同步相关结论", pendingTurn: "a2")
                approvals.append("related-direction")
            }
            var related = try await awaitApproval("related-2", replacing: first)
            let primary = try await revision(root, "a1")
            let pending = try await revision(root, "a2")
            try check(primary.history?.last?.source?.contains(latest) == true && pending.history?.isEmpty != false,
                      "Primary must already be durable while the affected round still awaits approval")
            if phase == "permission" {
                var change = BridgeRequest("aiPermission")
                change.root = root
                change.conversationId = "root"
                change.permission = .readOnly
                let _: AINotebook = try await Bridge.required(change)
            } else if phase == "version" {
                let row = try require(pending.rows.first, "Missing row for the late user save")
                var change = BridgeRequest("aiRevisionCommit")
                change.root = root
                change.conversationId = "root"
                change.turnId = "a2"
                change.revisionVersion = pending.version
                let parts = row.parts + [.init(kind: "text", value: " 另一个窗口的手稿。")]
                change.revisionChanges = [.init(row: row.id, position: "replace", paragraphs: [.init(level: row.level, parts: parts)])]
                let _: AIRevision = try await Bridge.required(change)
            } else if phase == "feedback" || phase == "direction" {
                let previous = related
                try enterOpinion("连带审批意见", in: related)
                related = try await awaitApproval("related-2", replacing: previous)
                let afterFeedback = try await revision(root, "a2")
                try check(afterFeedback.history?.isEmpty != false && afterFeedback.version == pending.version,
                          "Related feedback changed the target without approval")
                approvals.append("related-feedback")
            }
            approvals.append("related-2")
            if phase == "close" { related.performClose(nil) }
            else { try decide(phase != "deny", in: related) }
        }
        var viewport: [[String: Any]] = []
        if phase == "viewport" {
            let scroll = try require(reader.enclosingScrollView, "Reader has no enclosing scroll view")
            let clip = scroll.contentView
            let port = URL(fileURLWithPath: root)
            let landmark = "无关答复的第 18 段。"
            func readingY() -> CGFloat? {
                let target = (reader.string as NSString).range(of: landmark)
                guard target.location != NSNotFound, let layout = reader.layoutManager else { return nil }
                layout.ensureLayout(forCharacterRange: target)
                let glyph = layout.glyphIndexForCharacter(at: target.location)
                return layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY +
                    reader.textContainerOrigin.y - clip.bounds.minY
            }
            for (name, published) in [("primary", "原轮新增第 22 段。"), ("related", "连带轮新增第 16 段。")] {
                try await until("\(name) model holds its write") {
                    FileManager.default.fileExists(atPath: port.appendingPathComponent(name + ".entered").path)
                }
                let y = try require(readingY(), "Later paragraph missing")
                var target = clip.bounds
                target.origin.y += y - target.height * 0.6
                clip.scroll(to: clip.constrainBoundsRect(target).origin)
                scroll.reflectScrolledClipView(clip)
                let beforeWheel = clip.bounds.minY
                let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                    wheel1: -52, wheel2: 0, wheel3: 0)
                if let wheel, let event = NSEvent(cgEvent: wheel) { scroll.scrollWheel(with: event) }
                try await until("the user scrolled while the model is held") { clip.bounds.minY > beforeWheel + 10 }
                try check(window.makeFirstResponder(reader), "Could not focus the later reply")
                reader.setSelectedRange((reader.string as NSString).range(of: landmark))
                try await Task.sleep(for: .milliseconds(90))
                let startY = try require(readingY(), "Later paragraph missing before the revision")
                try check(startY > 0 && startY < clip.bounds.height, "Later paragraph outside view before the revision")
                let heapBefore = heap()
                let began = ContinuousClock.now
                FileManager.default.createFile(atPath: port.appendingPathComponent(name + ".release").path, contents: Data())
                try await until("the saved \(name) revision is in the reader") { reader.string.contains(published) }
                let first = began.duration(to: .now)
                try await Task.sleep(for: .milliseconds(160))
                let settled = began.duration(to: .now)
                let net = heap() - heapBefore
                let finalY = try require(readingY(), "Later paragraph missing after the revision")
                let focus = window.firstResponder === reader
                let selected = reader.selectedRange() == (reader.string as NSString).range(of: landmark)
                let visible = views(reader).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
                func ms(_ span: Duration) -> Double {
                    Double(span.components.seconds) * 1_000 + Double(span.components.attoseconds) / 1e15
                }
                if ProcessInfo.processInfo.environment["TEXEED_RECORD_REVISION_VIEWPORT"] != "1" {
                    try check(abs(finalY - startY) < 0.5 && focus && selected,
                              "Revision shifted later reading: \(startY) → \(finalY), focus: \(focus), selection: \(selected)")
                }
                viewport.append(["stage": name, "startY": startY, "finalY": finalY, "focus": focus, "selection": selected,
                                 "visibleMs": ms(first), "settledMs": ms(settled), "netHeap": net, "visibleControls": visible])
            }
        }
        try await until("AI write-back completed") {
            let values = texts(pane)
            if primaryPublished == nil && (values.contains("原轮已保存，正在复核相关轮次…") || values.contains { $0.hasPrefix("AI 修订已写回原轮") }) {
                primaryPublished = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            }
            return values.contains { $0.hasPrefix("AI 修订已写回原轮") }
        }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        try await Task.sleep(for: .milliseconds(520))
        pane.layoutSubtreeIfNeeded()
        let settledHeap = heap() - startHeap
        let controls = views(pane).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        try await checkBook()
        try check(approvalWindow() == nil && foreground == NSWorkspace.shared.frontmostApplication?.processIdentifier,
                  "An approval remained or another app was activated")
        let primary = try await revision(root, "a1")
        let related = try await revision(root, "a2")
        return ["approvals": approvals, "approvalLayout": approvalLayout, "viewport": viewport,
                "elapsedMilliseconds": elapsed, "visiblePrimaryMilliseconds": primaryPublished ?? elapsed,
                "approvalReadyMilliseconds": approvalReady ?? 0, "approvalVisibleControls": approvalControls,
                "netLiveHeapAt520ms": settledHeap, "visibleControls": controls, "primaryHistory": primary.history?.count ?? 0,
                "relatedHistory": related.history?.count ?? 0, "foregroundUnchanged": true]
            .merging(waiting) { _, latest in latest }
    }

    private static func revision(_ root: String, _ turn: String) async throws -> AIRevision {
        var request = BridgeRequest("aiRevision")
        request.root = root
        request.conversationId = "root"
        request.turnId = turn
        return try await Bridge.required(request)
    }

    private static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    private static func check(_ value: @autoclosure () -> Bool, _ message: String) throws { if !value() { throw Failure(message) } }
    private static func require<T>(_ value: T?, _ message: String) throws -> T { guard let value else { throw Failure(message) }; return value }
    private static func until(_ label: String, _ test: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(22)
        while !test() {
            if ContinuousClock.now > deadline { throw Failure("Timeout: " + label) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
    private static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }
}
