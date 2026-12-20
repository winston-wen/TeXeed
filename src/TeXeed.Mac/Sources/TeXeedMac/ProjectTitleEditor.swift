import AppKit

/// Installed only while a project alias is being edited. Leave the rest of the
/// native title bar to AppKit for dragging and double-click zoom.
@MainActor final class ProjectTitleEditor: NSTextField, NSTextFieldDelegate {
    private var save: ((String) -> Void)?

    static func begin(in window: NSWindow, at location: NSPoint, alias: String, save: @escaping (String) -> Void) -> Bool {
        guard let bar = window.standardWindowButton(.closeButton)?.superview, window.attachedSheet == nil,
              bar.bounds.height > 0, !bar.isHiddenOrHasHiddenAncestor else { return false }
        let point = bar.convert(location, from: nil)
        let font = NSFont.titleBarFont(ofSize: NSFont.systemFontSize)
        let width = (window.title as NSString).size(withAttributes: [.font: font]).width
        guard bar.bounds.contains(point), point.x > 80, abs(point.x - bar.bounds.midX) <= width / 2 + 10 else { return false }
        let field = ProjectTitleEditor()
        field.save = save
        field.stringValue = alias
        field.placeholderString = "留空使用文件夹名"
        field.setAccessibilityLabel("项目别名")
        field.font = font
        field.alignment = .center
        field.delegate = field
        let size = min(bar.bounds.width - 164, max(220, width + 40))
        field.frame = NSRect(x: bar.bounds.midX - size / 2, y: bar.bounds.midY - 11, width: size, height: 22)
        field.autoresizingMask = [.minXMargin, .maxXMargin]
        bar.addSubview(field, positioned: .above, relativeTo: nil)
        field.selectText(nil)
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        let commit = save
        save = nil
        removeFromSuperview()
        commit?(stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard commandSelector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        save = nil
        window?.makeFirstResponder(nil)
        removeFromSuperview()
        return true
    }
}
