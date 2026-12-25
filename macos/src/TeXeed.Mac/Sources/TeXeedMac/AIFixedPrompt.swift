import AppKit
import CoreText

/// Fixed, owner-centered application-modal forms used by AI workspace actions.
@MainActor final class AIFixedPrompt: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    enum Form {
        case rename(String)
        case bookmark(String)
        case deleteConnection(name: String, provider: String, detail: String)

        var title: String {
            switch self {
            case .rename: "重命名 AI 对话"
            case .bookmark: "添加标签"
            case .deleteConnection: "删除连接"
            }
        }
        var identifier: String {
            switch self {
            case .rename: "TeXeed.AI.RenameConversation"
            case .bookmark: "TeXeed.AI.AddBookmark"
            case .deleteConnection: "TeXeed.AI.DeleteConnection"
            }
        }
    }

    private enum Confirmation {
        case beforeClose((String) async throws -> Void)
        case afterClose((String) -> Void)
    }

    private static var presented: AIFixedPrompt?
    private let form: Form
    private let confirmation: Confirmation
    private let window: TeXeedWindow
    private let cancel: ApprovalButton
    private let accept: ApprovalButton
    private let input: AIHistoryField?
    private let stack: NSView
    private let row: NSView
    private var resizeWorkArea: NSRect?
    private var fieldSelection: NSRange?
    private var saving = false
    private var acceptedText = ""

    static func rename(_ title: String, over owner: NSWindow, save: @escaping (String) async throws -> Void) {
        present(.rename(title), over: owner, confirmation: .beforeClose(save))
    }

    static func bookmark(_ seed: String, over owner: NSWindow, save: @escaping (String) -> Void) {
        present(.bookmark(seed), over: owner, confirmation: .afterClose(save))
    }

    static func deleteConnection(name: String, provider: String, detail: String, over owner: NSWindow, confirm: @escaping () -> Void) {
        present(.deleteConnection(name: name, provider: provider, detail: detail), over: owner, confirmation: .afterClose { _ in confirm() })
    }

    private static func present(_ form: Form, over owner: NSWindow, confirmation: Confirmation) {
        guard presented == nil, owner.attachedSheet == nil, NSApp.modalWindow == nil else { return }
        let dark = owner.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let prompt = AIFixedPrompt(form: form, palette: Palette(dark: dark), confirmation: confirmation)
        presented = prompt
        // Start the native event loop from the run loop itself, not from a Swift
        // task or dispatch callback blocked on an asynchronous durable save.
        CFRunLoopPerformBlock(CFRunLoopGetMain(), RunLoop.Mode.default.rawValue as NSString) { [weak owner] in
            MainActor.assumeIsolated {
                guard let owner, owner.isVisible, owner.attachedSheet == nil, NSApp.modalWindow == nil else {
                    presented = nil
                    return
                }
                prompt.run(over: owner)
            }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    private init(form: Form, palette: Palette, confirmation: Confirmation) {
        self.form = form
        self.confirmation = confirmation
        let client = Surface()
        client.setAccessibilityIdentifier(form.identifier + ".Client")
        let stack = Surface()
        stack.setAccessibilityIdentifier(form.identifier + ".Stack")
        let row = Surface()
        row.setAccessibilityIdentifier(form.identifier + ".Actions")
        self.stack = stack
        self.row = row
        let width: CGFloat, margin: CGFloat, buttonY: CGFloat, buttonHeight: CGFloat, gap: CGFloat
        let sidePadding: CGFloat
        var darkCaption = palette.dark
        let field: AIHistoryField?
        let actionCaption: String
        func label(_ text: String, muted: Bool, role: String) -> NSTextField {
            let label = NSTextField(wrappingLabelWithString: "")
            label.attributedStringValue = AIBranchNavigationTypography.label(text, size: 13, ink: muted ? palette.muted : palette.chatInk)
            label.setAccessibilityIdentifier(form.identifier + "." + role)
            stack.addSubview(label)
            return label
        }
        // Keep fractional WPF line boxes while only rounding the outer window to device pixels.
        let inputHeight: CGFloat = 13 * 1.25 + 2 * (6 + 1)
        let labelHeight: CGFloat = 17.29
        let actionGap: CGFloat = 12
        switch form {
        case .rename(let title):
            width = 320; margin = 20; gap = 6; sidePadding = 13
            buttonY = margin + inputHeight + actionGap
            buttonHeight = labelHeight + 2 * (7 + 1)
            actionCaption = "确定"
            let entry = AIHistoryField()
            entry.maximumLength = 200
            entry.stringValue = title
            entry.setAccessibilityLabel("AI 对话标题")
            entry.frame = NSRect(x: 0, y: 0, width: width - 2 * margin, height: inputHeight)
            field = entry
        case .bookmark(let seed):
            width = 367; margin = 18; gap = 11; sidePadding = 14
            let inputY = labelHeight + 8
            buttonY = margin + inputY + inputHeight + actionGap
            buttonHeight = labelHeight + 2 * (4 + 1)
            actionCaption = "添加"
            darkCaption = false
            let heading = label("标签名称", muted: false, role: "Label")
            heading.frame = NSRect(x: 0, y: 0, width: width - 2 * margin, height: labelHeight)
            let entry = AIHistoryField()
            entry.maximumLength = 120
            entry.stringValue = String(String.UnicodeScalarView(seed.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.prefix(40)))
            entry.setAccessibilityLabel("标签名称")
            entry.frame = NSRect(x: 0, y: inputY, width: width - 2 * margin, height: inputHeight)
            field = entry
        case .deleteConnection(let name, let provider, let detail):
            width = 370; margin = 20; buttonHeight = 33; gap = 6; sidePadding = 13
            actionCaption = "删除"
            let textWidth = width - 2 * margin
            let heading = label("删除「\(name)」？", muted: false, role: "Label")
            let headingHeight = Self.labelHeight(heading.attributedStringValue, width: textWidth)
            heading.frame = NSRect(x: 0, y: 0, width: textWidth, height: headingHeight)
            let body = label(provider + "\n" + detail, muted: true, role: "Detail")
            let bodyHeight = Self.labelHeight(body.attributedStringValue, width: textWidth)
            body.frame = NSRect(x: 0, y: headingHeight + 6, width: textWidth, height: bodyHeight)
            buttonY = margin + body.frame.maxY + 16
            field = nil
        }
        input = field
        if let field {
            field.apply(palette)
            field.setAccessibilityIdentifier(form.identifier + ".Input")
            stack.addSubview(field)
        }
        cancel = ApprovalButton("取消", palette: palette, sidePadding: sidePadding)
        accept = ApprovalButton(actionCaption, palette: palette, sidePadding: sidePadding)
        let trailing: CGFloat = 3
        let leading: CGFloat = field != nil && margin == 18 ? 0 : 3
        let rowWidth = leading + cancel.preferredWidth + gap + accept.preferredWidth + trailing
        row.frame = NSRect(x: width - 2 * margin - rowWidth, y: buttonY - margin, width: rowWidth, height: buttonHeight)
        cancel.frame = NSRect(x: leading, y: 0, width: cancel.preferredWidth, height: buttonHeight)
        accept.frame = NSRect(x: cancel.frame.maxX + gap, y: 0, width: accept.preferredWidth, height: buttonHeight)
        cancel.setAccessibilityIdentifier(form.identifier + ".Cancel")
        accept.setAccessibilityIdentifier(form.identifier + ".Accept")
        row.addSubview(cancel)
        row.addSubview(accept)
        stack.addSubview(row)
        let panelHeight = buttonY + buttonHeight + margin
        stack.frame = NSRect(x: margin, y: margin, width: width - 2 * margin, height: panelHeight - 2 * margin)
        client.addSubview(stack)
        client.ink = palette.editor

        let outer = NSRect(x: 0, y: 0, width: width + AIToolWindowFrame.horizontalInset,
                          height: ceil(panelHeight * 2) / 2 + AIToolWindowFrame.verticalInset)
        window = TeXeedWindow(contentRect: outer, styleMask: [.titled, .closable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        super.init()
        window.title = form.title
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.standardWindowButton(.closeButton)?.isHidden = true
        window.collectionBehavior.insert(.fullScreenNone)
        window.isMovableByWindowBackground = false
        window.isReleasedWhenClosed = false
        window.backgroundColor = palette.editor
        window.appearance = NSAppearance(named: palette.dark ? .darkAqua : .aqua)
        window.contentView = AIToolWindowFrame(client: client, title: form.title, resizable: false, darkCaption: darkCaption)
        window.setAccessibilityIdentifier(form.identifier)
        window.enableCaptionMenu(maximized: false, captionHeight: AIToolWindowFrame.captionHeight) { _ in }
        window.delegate = self
        window.onKeyDown = { [weak self] event in self?.keyDown(event) ?? false }
        input?.delegate = self
        window.initialFirstResponder = input ?? cancel
        window.autorecalculatesKeyViewLoop = false
        cancel.fire = { [weak self] in self?.dismiss(.cancel) }
        accept.fire = { [weak self] in self?.submit() }
        updateEnabled()
    }

    private static func labelHeight(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
        let size = text.boundingRect(with: NSSize(width: width, height: 10000), options: [.usesLineFragmentOrigin, .usesFontLeading]).size
        let lines = max(1, (size.height / 17.29).rounded())
        return (lines * 17.29 * 2).rounded() / 2
    }

    private func run(over owner: NSWindow) {
        let previousFocus = owner.firstResponder
        let work = owner.screen?.visibleFrame ?? owner.frame
        resizeWorkArea = work
        fitRenameWidth(redraw: false)
        let frame = window.frame
        let x = min(max(owner.frame.midX - frame.width / 2, work.minX), work.maxX - frame.width)
        let y = min(max(owner.frame.midY - frame.height / 2, work.minY), work.maxY - frame.height)
        window.setFrameOrigin(NSPoint(x: x, y: y))
        window.alphaValue = owner.alphaValue
        owner.addChildWindow(window, ordered: .above)
        window.makeKeyAndOrderFront(nil)
        if let input { input.selectText(nil) } else { _ = window.makeFirstResponder(cancel) }
        let response = NSApp.runModal(for: window)
        Self.presented = nil
        owner.removeChildWindow(window)
        window.orderOut(nil)
        if owner.isVisible {
            if NSApp.isActive { owner.makeKeyAndOrderFront(nil) }
            if let previousFocus, (previousFocus as? NSView)?.window === owner || previousFocus === owner {
                _ = owner.makeFirstResponder(previousFocus)
            }
        }
        if response == .OK, case .afterClose(let action) = confirmation { action(acceptedText) }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        dismiss(.cancel)
        return false
    }

    private func dismiss(_ response: NSApplication.ModalResponse) {
        guard !saving, NSApp.modalWindow === window else { return }
        NSApp.stopModal(withCode: response)
    }

    private var text: String {
        rawText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var rawText: String { input?.currentEditor()?.string ?? input?.stringValue ?? "" }

    private func fitRenameWidth(redraw: Bool) {
        guard case .rename = form, let input, let font = input.font, let work = resizeWorkArea else { return }
        let text = AIReadingEmoji.style(rawText, attributes: [.font: font])
        let advance = CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text), nil, nil, nil)
        // The field includes WPF's 18-point border/padding and 4-point text inset.
        let wanted = max(280, (advance * 2).rounded() / 2 + 22)
        let new = min(wanted, max(1, work.width + 2 - 40))
        guard abs(new - input.frame.width) >= 0.5 else { return }
        input.frame.size.width = new
        stack.frame.size.width = new
        row.frame.origin.x = new - row.frame.width
        var frame = window.frame
        frame.size.width = new + 40 + AIToolWindowFrame.horizontalInset
        if redraw { frame.origin.x = max(work.minX - AIToolWindowFrame.rim, min(frame.minX, work.maxX + AIToolWindowFrame.rim - frame.width)) }
        window.setFrame(frame, display: redraw)
    }

    private func updateEnabled() {
        input?.isEnabled = !saving
        cancel.isEnabled = !saving
        if case .rename = form { accept.isEnabled = !saving && !text.isEmpty }
        else { accept.isEnabled = !saving }
    }

    func controlTextDidChange(_ notification: Notification) {
        fitRenameWidth(redraw: true)
        updateEnabled()
    }

    private func submit() {
        guard accept.isEnabled, !saving else { return }
        let value = text
        guard input == nil || !value.isEmpty else { return }
        switch confirmation {
        case .afterClose:
            acceptedText = value
            dismiss(.OK)
        case .beforeClose(let action):
            saving = true
            updateEnabled()
            Task { [self] in
                do {
                    try await action(value)
                    saving = false
                    dismiss(.OK)
                } catch {
                    saving = false
                    updateEnabled()
                }
            }
        }
    }

    private func keyDown(_ event: NSEvent) -> Bool {
        let fieldEditor = input?.currentEditor() as? NSTextView
        guard fieldEditor?.hasMarkedText() != true else { return false }
        if saving { return true }
        switch event.keyCode {
        case 48:
            guard event.modifierFlags.intersection([.control, .command, .option]).isEmpty else { return false }
            var cycle: [NSView] = []
            if let input { cycle.append(input) }
            cycle.append(cancel)
            if accept.isEnabled { cycle.append(accept) }
            let current: NSResponder? = fieldEditor != nil && window.firstResponder === fieldEditor ? input : window.firstResponder
            let offset = event.modifierFlags.contains(.shift) ? -1 : 1
            let index = cycle.firstIndex { $0 === current } ?? (offset > 0 ? -1 : 0)
            let next = cycle[(index + offset + cycle.count) % cycle.count]
            if let field = next as? NSTextField {
                field.selectText(nil)
                if let editor = field.currentEditor() as? NSTextView, let fieldSelection,
                   NSMaxRange(fieldSelection) <= editor.string.utf16.count {
                    editor.setSelectedRange(fieldSelection)
                }
            } else {
                if let fieldEditor { fieldSelection = fieldEditor.selectedRange() }
                _ = window.makeFirstResponder(next)
            }
            return true
        case 36, 76:
            if window.firstResponder === cancel || (input == nil && window.firstResponder !== accept) { dismiss(.cancel) }
            else { submit() }
            return true
        case 53:
            dismiss(.cancel)
            return true
        default: return false
        }
    }

    private final class Surface: NSView {
        override var isFlipped: Bool { true }
        var ink: NSColor?
        override func draw(_ dirtyRect: NSRect) {
            ink?.setFill()
            if ink != nil { dirtyRect.intersection(bounds).fill() }
        }
    }
}
