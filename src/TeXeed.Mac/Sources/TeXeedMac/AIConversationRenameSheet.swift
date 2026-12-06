import AppKit

@MainActor final class AIConversationRenameSheet: NSObject, NSTextFieldDelegate {
    private let sheet = TeXeedWindow(contentRect: NSRect(x: 0, y: 0, width: 324, height: 96),
                                     styleMask: [.titled], backing: .buffered, defer: false)
    private let input = NSTextField()
    private let accept = ActionButton("确定", fire: {})
    private let cancel = ActionButton("取消", fire: {})
    private let rename: @MainActor (String) async throws -> Void
    private var saving = false

    init(title: String, rename: @escaping @MainActor (String) async throws -> Void) {
        self.rename = rename
        super.init()
        sheet.title = "重命名 AI 对话"
        sheet.initialFirstResponder = input
        input.formatter = ConversationTitleFormatter()
        input.stringValue = title
        input.setAccessibilityLabel("AI 对话标题")
        input.delegate = self
        for button in [cancel, accept] {
            button.isBordered = true
            button.bezelStyle = .rounded
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 68).isActive = true
        }
        accept.keyEquivalent = "\r"
        cancel.keyEquivalent = "\u{1b}"
        accept.fire = { [weak self] in self?.save() }
        cancel.fire = { [weak self] in self?.dismiss() }
        let actions = NSStackView(views: [NSView(), cancel, accept])
        actions.orientation = .horizontal
        actions.alignment = .centerY
        let stack = NSStackView(views: [input, actions])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 14, right: 20)
        if let content = sheet.contentView { addPinned(stack, to: content) }
        for row in [input, actions] {
            row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        }
        updateControls()
    }

    func show(in owner: NSWindow) {
        owner.beginSheet(sheet) { [self] _ in sheet.orderOut(nil) }
        input.selectText(nil)
    }

    private var enteredTitle: String { input.currentEditor()?.string ?? input.stringValue }

    private func updateControls() {
        input.isEnabled = !saving
        cancel.isEnabled = !saving
        accept.isEnabled = !saving && enteredTitle.utf16.count <= ConversationTitleFormatter.limit &&
            !enteredTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func dismiss() {
        guard !saving else { return }
        sheet.sheetParent?.endSheet(sheet, returnCode: .cancel)
    }

    private func save() {
        guard accept.isEnabled, !saving else { return }
        let title = enteredTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        saving = true
        updateControls()
        Task {
            do {
                try await rename(title)
                sheet.sheetParent?.endSheet(sheet, returnCode: .OK)
            } catch {
                saving = false
                updateControls()
                input.selectText(nil)
            }
        }
    }

    func controlTextDidChange(_ notification: Notification) { updateControls() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            dismiss()
            return true
        }
        if selector == #selector(NSResponder.insertNewline(_:)) {
            save()
            return true
        }
        return false
    }
}

private final class ConversationTitleFormatter: Formatter {
    static let limit = 200

    override func string(for obj: Any?) -> String? { obj as? String }

    override func getObjectValue(_ obj: AutoreleasingUnsafeMutablePointer<AnyObject?>?, for string: String,
                                 errorDescription error: AutoreleasingUnsafeMutablePointer<NSString?>?) -> Bool {
        obj?.pointee = string as NSString
        return true
    }

    override func isPartialStringValid(_ partialString: String,
                                       newEditingString newString: AutoreleasingUnsafeMutablePointer<NSString?>?,
                                       errorDescription error: AutoreleasingUnsafeMutablePointer<NSString?>?) -> Bool {
        partialString.utf16.count <= Self.limit
    }
}
