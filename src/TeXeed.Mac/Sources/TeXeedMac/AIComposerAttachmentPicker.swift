import AppKit

/// The three attachment commands have separate titles and selection rules.
enum AIComposerAttachmentPicker: String {
    case upload
    case reference
    case directory

    @MainActor func makePanel(projectRoot: String) -> NSOpenPanel {
        let panel = NSOpenPanel()
        switch self {
        case .upload: panel.title = "选择附件"
        case .reference: panel.title = "选择要引用的文件"
        case .directory: panel.title = "选择附件文件夹"
        }
        panel.canChooseFiles = self != .directory
        panel.canChooseDirectories = self == .directory
        panel.allowsMultipleSelection = self != .directory
        panel.directoryURL = URL(fileURLWithPath: projectRoot, isDirectory: true)
        return panel
    }
}
