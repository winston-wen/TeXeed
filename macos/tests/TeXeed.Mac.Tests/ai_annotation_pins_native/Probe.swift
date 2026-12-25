import AppKit
import PDFKit
import Darwin

@MainActor private final class ProbeWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor @main private enum Probe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task {
            do {
                let data = try JSONSerialization.data(withJSONObject: try await run(), options: .sortedKeys)
                print(String(decoding: data, as: UTF8.self))
                exit(0)
            } catch {
                fputs(error.localizedDescription + "\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    static func run() async throws -> [String: Any] {
        let root = CommandLine.arguments[1]
        let baseline = CommandLine.arguments.contains("--before")
        let existingPresenter = CommandLine.arguments.contains("--presentation-before")
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let draft = "主输入框未提交的内容"
        let window = ProbeWindow(contentRect: NSRect(x: -4100, y: 35, width: 970, height: 870),
                                 styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        let host = try require(window.contentView, "Missing AppKit host")
        let pane = AIWorkspaceView(frame: host.bounds)
        pane.autoresizingMask = [.width, .height]
        host.addSubview(pane)
        window.orderBack(nil)
        let controller = AIWorkspaceController(view: pane, window: window)
        controller.show(root: root, selecting: "annotation-focus")
        let reader = try require(views(pane).compactMap { $0 as? AIReadingTextView }.first, "Missing reader")
        let composer = try require(views(pane).compactMap { $0 as? NSTextView }
            .first { $0.accessibilityLabel() == "AI 对话输入" }, "Missing composer")
        let clipView = try require(reader.enclosingScrollView?.contentView, "Missing reading viewport")
        _ = try await wait("existing conversations and annotations to load") {
            reader.string.contains("第二行也需要批注") && composer.string == draft ? true : nil
        }
        let original = try await notebook(root)
        let originalConversation = try require(original.conversations.first, "Missing saved conversation")
        let ids = originalConversation.references.map(\.id)
        try check(ids.count == 2 && Set(ids).count == 2, "Expected exactly two stored references")
        let source = reader.string as NSString
        let firstSource = source.range(of: "我们选中")
        let secondSource = source.range(of: "第二行也")
        try check(firstSource.location != NSNotFound && secondSource.location != NSNotFound, "Missing exact answer source")
        reader.scrollRangeToVisible(firstSource)
        host.layoutSubtreeIfNeeded()
        var observations: [String: Any] = [:]
        let candidates = [("原批注一", "乙", firstSource), ("原批注二", "丙", secondSource)]

        func pin(_ id: String) -> NSButton? {
            views(pane).compactMap { $0 as? NSButton }
                .first { $0.accessibilityIdentifier() == "TeXeed.AIAnswerAnnotation.\(id)" &&
                    !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }
        }
        func visibleControls() -> Int {
            views(pane).compactMap { $0 as? NSControl }
                .filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        }
        if baseline {
            try check(ids.allSatisfy { pin($0) == nil }, "The baseline has an original reading pin")
        } else {
            _ = try await wait("both original numbered annotation pins") {
                ids.allSatisfy { pin($0) != nil } ? true : nil
            }
        }
        #if MULTI_PINS
        if CommandLine.arguments.contains("--notes") {
            func bodies() -> [NSButton] {
                views(pane).compactMap { $0 as? NSButton }.filter { $0.accessibilityIdentifier() == "TeXeed.AI.NoteBody" }
            }
            func noteBody() -> NSButton? { bodies().first { $0.title.hasPrefix("原批注一") } }
            let note = try await wait("pending note in wide view") { noteBody() }
            try check(note.title.count == 151 && note.title.hasSuffix("…"), "Note must preserve 150 graphemes")
            let sourceRect = window.convertFromScreen(reader.firstRect(forCharacterRange: firstSource, actualRange: nil))
            try check(note.convert(note.bounds, to: nil).minX > sourceRect.maxX, "Note overlaps the excerpt")
            func press(_ title: String) throws {
                let button = try require(noteBody()?.superview?.subviews.compactMap { $0 as? NSButton }
                    .first { $0.title == title }, "Missing note action " + title)
                button.performClick(nil)
            }
            try press("展开")
            try check(noteBody()?.title.hasSuffix("末尾") == true, "Incomplete note")
            try press("缩短")
            try press("收起")
            try check(noteBody() == nil, "Did not hide the note")
            try require(pin(ids[0]), "Missing collapsed number").performClick(nil)
            _ = try await wait("reopening the note") { noteBody() }
            window.setContentSize(NSSize(width: 520, height: 870))
            host.layoutSubtreeIfNeeded()
            _ = try await wait("narrow note below its source") {
                guard let body = noteBody() else { return nil as Bool? }
                let glyph = window.convertFromScreen(reader.firstRect(forCharacterRange: firstSource, actualRange: nil))
                let box = body.convert(body.bounds, to: nil)
                return box.width > 260 && box.maxY < glyph.minY ? true : nil
            }
            try check(!reader.string.contains("原批注一") && composer.string == draft, "Note contaminated the answer or draft")
            try check(try await notebook(root).conversations.first?.references == originalConversation.references, "Note controls modified the saved entries")
            return ["notes": true, "wide": true, "narrow": true, "draft": composer.string]
        }
        if CommandLine.arguments.contains("--multi") {
            let target = AIWorkspaceController(view: AIWorkspaceView(frame: host.bounds), window: window)
            target.show(root: root, selecting: "target")
            target.onOpenConversation = { _,_,_,_ in }
            controller.annotationController = { $0 == "target" ? target : nil }
            controller.annotationOwner = { _ in target }
            target.onPinsChanged = { [weak target] in pane.setExternalPins(target?.crossReferences ?? []) }
            pane.annotationDestinations = {
                [("annotation-focus","源会话"),("two","同一标题甲甲"),("three","同一标题甲乙"),
                 ("four","第四个会话"),("target","🌱第五个会话")].map { .init(id: $0.0, title: $0.1) }
            }
            reader.setSelectedRange(firstSource)
            let glyph = reader.firstRect(forCharacterRange: firstSource, actualRange: nil)
            let point = window.convertPoint(fromScreen: .init(x: glyph.midX, y: glyph.midY))
            let event = try require(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "event")
            let savedDestinations = pane.annotationDestinations
            let cases = [("A","B",155.20),("123456","B",174.23),("甲乙丙丁戊己","B",199.05),
                         ("🌱第五个会","B",203.52),("A","A",178.53),("123456","12345X",205.27),
                         ("甲乙丙丁戊己","甲乙丙丁戊庚",230.08),("🌱第五个会","🌱第五个会话",234.56)]
            var widths: [CGFloat] = []
            for (first,second,expected) in cases {
                pane.annotationDestinations = { [.init(id:"annotation-focus", title:first), .init(id:"target", title:second)] }
                let sample = try require(reader.contextMenu?(event) as? AIReadingCommandMenu, "two targets")
                widths.append(sample.commandWidth)
                if !CommandLine.arguments.contains("--previous-menu") {
                    try check(abs(sample.commandWidth - expected) < 0.01 && sample.items[0].toolTip == first,
                              "menu width for \(first): \(sample.commandWidth) vs \(expected)")
                }
            }
            pane.annotationDestinations = savedDestinations
            let memory = mallocBytes()
            let started = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<40 {
                autoreleasepool { _ = reader.contextMenu?(event) }
            }
            let duration = Double(DispatchTime.now().uptimeNanoseconds - started) / 1e6
            let allocated = mallocBytes() - memory
            let menu = try require(reader.contextMenu?(event) as? AIReadingCommandMenu, "answer context")
            try check(menu.items.prefix(4).map(\.title) == ["批注到会话“源会话”","批注到会话“同一标题甲”（1）",
                "批注到会话“同一标题甲”（2）","批注到会话"] && abs(menu.commandWidth - 230.08) < 0.01, "Wrong direct captions or width: \(menu.items.map { $0.title }) \(menu.commandWidth)")
            let more = try require(menu.items[3].submenu, "missing child menu")
            try check(more.items.map(\.title) == ["第四个会话","🌱第五个会"] && more.items.last?.toolTip == "🌱第五个会话", "Wrong child menu")
            try check(pane.showReadingMenu(menu, at: reader.convert(point,from:nil), in:reader, fromPointer:true),
                      "could not open reading menu")
            func row(_ id: String) -> NSView? {
                for panel in window.childWindows ?? [] {
                    guard let body = panel.contentView else { continue }
                    body.layoutSubtreeIfNeeded()
                    if let match = views(body).first(where: { $0.accessibilityIdentifier() == "TeXeed.AI.ReadingCommand." + id }) {
                        return match
                    }
                }
                return nil
            }
            let parent = try require(row("3"), "missing native parent")
            try check(parent.accessibilityRole() == .menuItem && parent.accessibilityLabel() == "批注到会话", "submenu role")
            let parentWidth = parent.window?.frame.width ?? 0
            try check(abs(parentWidth-230.08)<1 && abs(parent.frame.height-25.24)<1, "parent geometry \(parentWidth) \(parent.frame)")
            try check(parent.accessibilityPerformPress(), "parent did not open")
            let child = try require(row("3.1"), "missing native child")
            let childWidth = child.window?.frame.width ?? 0
            try check(abs(childWidth-134.48)<1 && abs(child.frame.height-25.24)<1, "child geometry \(childWidth) \(child.frame)")
            try check(child.accessibilityPerformPress(), "target did not activate")
            let field: NSTextView = try await wait("target annotation editor focus") {
                NSApp.windows.compactMap(\.contentView).flatMap(views).compactMap { $0 as? NSTextView }
                    .first { $0.accessibilityLabel() == "批注文本" && $0.window?.isVisible == true && $0.window?.firstResponder === $0 }
            }
            let cross = try require(target.crossReferences.first, "missing target reference")
            try check(cross.sourceConversationId == "annotation-focus" && pin(cross.id) != nil, "missing source pin")
            field.insertText("跨栏批注", replacementRange: field.selectedRange())
            let confirm = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .control, timestamp: 0,
                windowNumber: field.window?.windowNumber ?? 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                isARepeat: false, keyCode: 36), "missing return")
            try check(field.performKeyEquivalent(with: confirm), "confirm failed")
            _ = try await wait("target saved with both drafts") {
                let book = try await notebook(root)
                return book.activeConversationId == "annotation-focus" && book.conversations.first?.references.count == 2 &&
                    book.conversations.last?.references.first?.text == "跨栏批注" && book.conversations.last?.draft == "另一份草稿" &&
                    book.conversations.first?.draft == draft && composer.string == draft ? true : nil
            }
            let sourceEditor = SourceEditor(frame: host.bounds)
            host.addSubview(sourceEditor)
            sourceEditor.annotationDestinations = pane.annotationDestinations
            sourceEditor.openDocument(path: root + "/main.tex", text: "sample selected text")
            var sent: String?
            sourceEditor.onAnnotateSelection = { [weak sourceEditor] quotes in
                if quotes.first?.text == "sample" { sent = sourceEditor?.annotationDestinationID }
            }
            host.layoutSubtreeIfNeeded()
            let input = try require(views(sourceEditor).compactMap { $0 as? NSTextView }
                .first { $0.string.hasPrefix("sample") }, "source input")
            let range = NSRange(location: 0, length: 6)
            input.setSelectedRange(range)
            let rect = input.firstRect(forCharacterRange: range, actualRange: nil)
            let mouse = try require(NSEvent.mouseEvent(with: .rightMouseDown,
                location: window.convertPoint(fromScreen: NSPoint(x: rect.midX, y: rect.midY)), modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 1), "source event")
            let choices = try require(input.menu(for: mouse)?.items[3].submenu, "source submenu")
            choices.performActionForItem(at: 1)
            try check(sent == "target", "Source selection destination")
            sourceEditor.removeFromSuperview()
            let pdf = PDFPreview(frame: host.bounds)
            host.addSubview(pdf)
            pdf.annotationDestinations = pane.annotationDestinations
            let url = URL(fileURLWithPath: root).appendingPathComponent("fixture.pdf")
            var media = CGRect(x: 0, y: 0, width: 400, height: 500)
            let context = try require(CGContext(url as CFURL, mediaBox: &media, nil), "PDF context")
            context.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            ("selected" as NSString).draw(at: .init(x: 50, y: 100), withAttributes: [.font: NSFont.systemFont(ofSize: 16)])
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
            context.closePDF()
            var captured: String?
            pdf.onAnnotateSelection = { [weak pdf] _,_ in captured = pdf?.capturedDestinationID }
            pdf.display(url)
            host.layoutSubtreeIfNeeded()
            let viewer = try require(views(pdf).compactMap { $0 as? PDFView }.first, "viewer")
            viewer.currentSelection = viewer.document?.selectionForEntireDocument
            let pdfMenu = pdf.contextMenu(at: viewer.convert(.init(x: 80, y: 100), to: nil))
            let pdfMore = try require(pdfMenu.items[4].submenu, "PDF submenu")
            pdfMore.performActionForItem(at: 1)
            _ = try await wait("asynchronous PDF destination") { captured == "target" ? true : nil }
            return ["cross": true, "source": true, "pdf": true, "widths": widths,
                    "fortyMenusMs": duration, "netHeap": allocated, "menuItems": menu.items.count]
        }
        #endif
        observations["readerVisibleControls"] = visibleControls()
        for (index, item) in candidates.enumerated() {
            let beforeY = clipView.bounds.minY
            let beforeBytes = mallocBytes()
            let start = DispatchTime.now().uptimeNanoseconds
            _ = window.makeFirstResponder(composer)
            var screenPin: NSRect?
            if baseline {
                let open = try require(views(pane).compactMap { $0 as? NSButton }.first { $0.title == "引用 · 2" }, "Missing references list")
                open.performClick(nil)
                let edits: [NSButton] = try await wait("the references list") {
                    let buttons = NSApp.windows.compactMap(\.contentView).flatMap(views)
                        .compactMap { $0 as? NSButton }.filter { $0.title == "编辑批注" && $0.window?.isVisible == true }
                    return buttons.count == 2 ? buttons : nil
                }
                edits[index].performClick(nil)
            } else {
                let target = try require(pin(ids[index]), "Missing visible annotation pin")
                let point = target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
                try check(host.hitTest(host.convert(point, from: nil)) === target, "The annotation frame does not hit its own button")
                let box = window.convertToScreen(target.convert(target.bounds, to: nil))
                screenPin = box
                let glyph = reader.firstRect(forCharacterRange: NSRange(location: item.2.location, length: 1), actualRange: nil)
                let viewport = window.convertToScreen(clipView.convert(clipView.bounds, to: nil))
                try check(target.title == String(index + 1) && target.accessibilityLabel() == "编辑批注 \(index + 1)",
                          "The pin number does not match the reference order")
                let offset = box.maxY - glyph.maxY
                observations["pin\(index + 1)TopDelta"] = offset
                // Record the pre-fix height drift without accepting it on a candidate.
                let knownDrift = CommandLine.arguments.contains("--before-resize-fix") && abs(offset - 18.5) < 0.1
                try check(abs(viewport.maxX - box.maxX - 2) < 1 && (abs(offset) < 8 || knownDrift),
                          "Pin \(box) glyph \(glyph) viewport \(viewport)")
                observations["pin\(index + 1)"] = ["frame": rect(box.offsetBy(dx: -viewport.minX, dy: -viewport.minY)),
                                                  "glyph": rect(glyph.offsetBy(dx: -viewport.minX, dy: -viewport.minY))]
                try click(at: point, in: window)
            }
            let field: NSTextView = try await wait("annotation editor with actual keyboard focus") {
                NSApp.windows.compactMap(\.contentView).flatMap(views).compactMap { $0 as? NSTextView }
                    .first { $0.accessibilityLabel() == "批注文本" && $0.window?.isVisible == true && $0.window?.firstResponder === $0 }
            }
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            let bytes = mallocBytes() - beforeBytes
            let caret = field.selectedRange()
            try check(field.string == item.0 && caret.location == (item.0 as NSString).length && caret.length == 0,
                      "The original annotation did not focus at the end of its own text")
            let popup = try require(field.window, "Missing annotation window")
            let popupViews = views(try require(popup.contentView, "Missing popup hierarchy"))
            var geometry: [String: Any] = ["width": popup.frame.width, "height": popup.frame.height,
                "visibleControls": popupViews.filter { ($0 is NSControl || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count]
            if !baseline && !existingPresenter {
                try check(popup.accessibilityIdentifier() == "TeXeed.AI.AnswerAnnotationPopup" && popup.parent === window,
                          "Annotation is not owned by the project window")
                let root = window.convertToScreen(host.convert(host.bounds, to: nil)).insetBy(dx: 8, dy: 8)
                let pin = try require(screenPin, "Missing annotation anchor frame")
                let wanted = NSPoint(x: max(root.minX, min(pin.minX, root.maxX - popup.frame.width)),
                                     y: max(root.minY, min(pin.minY - 4 - popup.frame.height, root.maxY - popup.frame.height)))
                try check(abs(wanted.x - popup.frame.minX) < 1.1 && abs(wanted.y - popup.frame.minY) < 1.1 &&
                          abs(popup.frame.width - 340) < 1 && abs(popup.frame.height - 158.29) < 1,
                          "Wrong window clamp, pin offset, or short popup size: \(popup.frame)")
                func local(_ view: NSView) -> NSRect {
                    let frame = popup.convertToScreen(view.convert(view.bounds, to: nil))
                    return NSRect(x: frame.minX - popup.frame.minX, y: popup.frame.maxY - frame.maxY,
                                  width: frame.width, height: frame.height)
                }
                var frames: [String: [CGFloat]] = [:]
                for (name, x, y, width, height) in [
                    ("Header", 13.0, 13.0, 314.0, 28.0), ("Delete", 243, 13, 28, 28),
                    ("Done", 273, 13, 54, 28), ("Field", 13, 49, 314, 75),
                    ("LineNumbers", 14.5, 50.5, 16, 72), ("ImageStatus", 13, 128, 314, 17.29)
                ] {
                    let control = try require(popupViews.first { $0.accessibilityIdentifier() == "TeXeed.AI.AnswerAnnotation" + name },
                                              "Missing annotation \(name)")
                    let frame = local(control)
                    frames[name] = rect(frame)
                    try check(abs(frame.minX - x) < 1.1 && abs(frame.minY - y) < 1.1 &&
                              abs(frame.width - width) < 1.1 && abs(frame.height - height) < 1.1,
                              "Annotation \(name) geometry: \(frame)")
                }
                geometry["frames"] = frames
                let escape = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: popup.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                    isARepeat: false, keyCode: 53), "Missing annotation Escape")
                popup.sendEvent(escape)
                try check(popup.isVisible && popup.firstResponder === field && field.selectedRange() == caret,
                          "Escape from within the annotation changed the popup focus or selection")
                if index == 0 {
                    let trash = try require(popupViews.compactMap { $0 as? NSButton }.first {
                        $0.accessibilityIdentifier() == "TeXeed.AI.AnswerAnnotationDelete"
                    }, "Missing trash control")
                    if CommandLine.arguments.contains("--focus") {
                        let done = try require(popupViews.first { $0.accessibilityIdentifier() == "TeXeed.AI.AnswerAnnotationDone" }, "Missing Done")
                        func tab(_ flags: NSEvent.ModifierFlags, _ target: NSView) throws {
                            let key = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                timestamp: 1, windowNumber: popup.windowNumber, context: nil,
                                characters: flags.contains(.shift) ? "\u{19}" : "\t", charactersIgnoringModifiers: "\t",
                                isARepeat: false, keyCode: 48), "Missing Tab")
                            popup.sendEvent(key)
                            try check(popup.firstResponder === target && field.string == item.0, "Tab moved outside annotation or changed text")
                        }
                        try check(window.firstResponder === window, "Background composer retained input focus")
                        try tab(.control, trash)
                        try tab([], done)
                        try tab(.shift, trash)
                        try tab(.shift, field)
                        try tab(.control, trash)
                        try tab([], done)
                        try tab([], field)
                        field.setSelectedRange(caret)
                        try click(at: trash.convert(NSPoint(x: 14, y: 14), to: nil), in: popup)
                        observations["deleteTookFocus"] = popup.firstResponder === trash
                        popup.sendEvent(escape)
                        try check(popup.isVisible && popup.firstResponder === trash && field.string == item.0,
                                  "Escape from the delete button moved focus or changed the comment")
                    } else {
                        trash.performClick(nil)
                    }
                    let hint = try require(popup.childWindows?.first { $0.accessibilityIdentifier() == "TeXeed.AI.AnswerAnnotationDeleteHint" },
                                           "First deletion did not open a separate hint")
                    let button = popup.convertToScreen(trash.convert(trash.bounds, to: nil))
                    try check(abs(hint.frame.minX - button.minX) <= 1 && abs(hint.frame.minY - button.maxY) <= 1 &&
                              abs(hint.frame.width - 86) <= 1 && abs(hint.frame.height - 25) <= 1,
                              "Delete hint does not sit above the button: \(hint.frame) vs \(button)")
                    _ = popup.makeFirstResponder(field)
                    field.insertText(Array(1...12).map { "\n批注第 \($0) 行" }.joined(), replacementRange: caret)
                    _ = try await wait("long annotation height and cleared deletion hint") {
                        abs(popup.frame.height - 286.29) < 1 && !hint.isVisible ? true : nil
                    }
                    try check(abs(clipView.bounds.minY - beforeY) < 0.6, "Growing the annotation moved the reading position")
                    window.setContentSize(NSSize(width: 520, height: 395))
                    _ = try await wait("keep the source draft within a narrower window") {
                        let available = window.convertToScreen(host.convert(host.bounds, to: nil)).insetBy(dx: 7, dy: 7)
                        return available.contains(popup.frame) && field.string.contains("批注第 12 行") &&
                            popup.firstResponder === field ? true : nil
                    }
                    #if NARROW_HOST
                    if CommandLine.arguments.contains("--narrow") {
                        pane.autoresizingMask = []
                        for (panelWidth, hostWidth, popupWidth) in [(433,364,340),(432,363,339),(410,341,317),
                                                                    (360,291,267),(300,231,220),(250,181,220),(215,146,220)] {
                            pane.setFrameSize(NSSize(width: CGFloat(panelWidth), height: host.bounds.height))
                            _ = try await wait("answer host and popup at \(panelWidth)") {
                                abs(pane.answerAnnotationHostWidth - CGFloat(hostWidth)) < 0.6 &&
                                abs(popup.frame.width - CGFloat(popupWidth)) < 0.6 &&
                                popup.firstResponder === field && field.string.contains("批注第 12 行") ? true : nil
                            }
                        }
                        pane.frame = host.bounds
                        pane.autoresizingMask = [.width, .height]
                    }
                    #endif
                    field.insertText(item.0, replacementRange: NSRange(location: 0, length: (field.string as NSString).length))
                    field.setSelectedRange(caret)
                    window.setContentSize(NSSize(width: 970, height: 870))
                    _ = try await wait("restore short annotation") { abs(popup.frame.height - 158.29) < 1 ? true : nil }
                    // The window resize is a separate operation. Restore the
                    // measured viewport for the paired confirm-without-scroll check.
                    geometry["resizeOffsetDelta"] = clipView.bounds.minY - beforeY
                    var target = clipView.bounds
                    target.origin.y = beforeY
                    clipView.scroll(to: clipView.constrainBoundsRect(target).origin)
                    reader.enclosingScrollView?.reflectScrolledClipView(clipView)
                }
            }
            (field.window?.firstResponder as? NSTextView)?.insertText(item.1, replacementRange: caret)
            try check(field.string == item.0 + item.1 && composer.string == draft, "Input reached another annotation or the composer")
            let modifiers: NSEvent.ModifierFlags = !baseline && index == 0 ? .control : .command
            let confirm = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                windowNumber: field.window?.windowNumber ?? 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                isARepeat: false, keyCode: 36), "Missing native Return event")
            try check(field.performKeyEquivalent(with: confirm), "The focused annotation did not handle its confirmation shortcut")
            _ = try await wait("annotation saved and popup closed") {
                let current = try await notebook(root).conversations.first
                return current?.references.first { $0.id == ids[index] }?.text == item.0 + item.1 &&
                    field.window?.isVisible != true ? true : nil
            }
            try check(abs(clipView.bounds.minY - beforeY) < 0.6,
                      "Editing the pin moved the reading position: \(beforeY) → \(clipView.bounds.minY)")
            observations["edit\(index + 1)"] = ["milliseconds": elapsed, "netLiveMallocBytes": bytes, "caret": caret.location, "geometry": geometry]
        }
        if !baseline {
            if !existingPresenter {
                let again = try require(pin(ids[0]), "Missing pin for live scroll")
                try click(at: again.convert(NSPoint(x: again.bounds.midX, y: again.bounds.midY), to: nil), in: window)
                let panel: NSWindow = try await wait("reopen before real rail drag") {
                    window.childWindows?.first { $0.accessibilityIdentifier() == "TeXeed.AI.AnswerAnnotationPopup" }
                }
                let rail = try require(reader.enclosingScrollView?.verticalScroller, "Missing reading rail")
                let knob = rail.rect(for: .knob)
                let p = rail.convert(NSPoint(x: knob.midX, y: knob.midY), to: nil)
                let q = NSPoint(x: p.x, y: p.y - 20)
                func event(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
                    try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                        eventNumber: 0, clickCount: 1, pressure: 1), "Missing rail drag event")
                }
                let before = clipView.bounds.minY
                NSApp.postEvent(try event(.leftMouseDragged, at: q), atStart: false)
                NSApp.postEvent(try event(.leftMouseUp, at: q), atStart: false)
                rail.mouseDown(with: try event(.leftMouseDown, at: p))
                try check(!panel.isVisible && abs(clipView.bounds.minY - before) > 1, "Real reading scroll did not close the answer popup")
                observations["closedOnLiveScroll"] = true
            }
            reader.scrollRangeToVisible(NSRange(location: source.length - 1, length: 1))
            _ = try await wait("offscreen pins removed") { ids.allSatisfy { pin($0) == nil } ? true : nil }
            window.setContentSize(NSSize(width: 480, height: 870))
            reader.scrollRangeToVisible(firstSource)
            _ = try await wait("pins after returning to the narrower reader") { ids.allSatisfy { pin($0) != nil } ? true : nil }
        }
        let final = try require(try await notebook(root).conversations.first, "Missing persisted conversation")
        try check(final.references.map(\.id) == ids && final.references.map(\.text) == ["原批注一乙", "原批注二丙"] &&
                  final.turns.count == originalConversation.turns.count && final.draft == draft && composer.string == draft,
                  "The application changed the reference identities, draft or unsent turn count")
        try check(front == NSWorkspace.shared.frontmostApplication?.processIdentifier, "The offscreen probe changed the foreground app")
        observations["referenceTexts"] = final.references.map(\.text)
        observations["draft"] = final.draft
        return observations
    }

    private static func click(at location: NSPoint, in window: NSWindow) throws {
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1), "Missing in-process pointer event")
        }
        NSApp.postEvent(try event(.leftMouseUp), atStart: true)
        window.sendEvent(try event(.leftMouseDown))
    }

    private static func notebook(_ root: String) async throws -> AINotebook {
        var request = BridgeRequest("aiNotebook")
        request.root = root
        return try await Bridge.required(request)
    }

    private static func wait<T>(_ reason: String, condition: () async throws -> T?) async throws -> T {
        for _ in 0..<150 {
            if let value = try await condition() { return value }
            try await Task.sleep(for: .milliseconds(15))
        }
        throw Failure("Timed out waiting for \(reason)")
    }

    private static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    private static func rect(_ value: NSRect) -> [CGFloat] { [value.minX, value.minY, value.width, value.height] }
    private static func mallocBytes() -> Int {
        var result = malloc_statistics_t()
        malloc_zone_statistics(nil, &result)
        return result.size_in_use
    }
    private static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }
    private static func check(_ value: Bool, _ message: String) throws {
        guard value else { throw Failure(message) }
    }
}
