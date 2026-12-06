from pathlib import Path
import shutil

for variant in ('base','candidate'):
    dst=Path(variant+'-probe')
    dst.mkdir(exist_ok=True)
    for src in Path(variant).glob('*.swift'):
        shutil.copy2(src,dst/src.name)
    p=dst/'AppDelegate.swift'
    s=p.read_text()
    a=s.index('@main struct TeXeedMain')
    b=s.index('@MainActor final class AppDelegate',a)
    s=s[:a]+s[b:]
    s=s.replace('private let defaults = UserDefaults.standard','private let defaults = UserDefaults(suiteName: ProcessInfo.processInfo.environment["TEXEED_DIAG_DEFAULTS"]!)!',1)
    s=s.replace('        window.makeKeyAndOrderFront(nil)\n        NSApp.activate(ignoringOtherApps: true)\n','',1)
    s=s.replace('        window.setFrameAutosaveName("TeXeed Main")\n','',1)
    s=s.replace('        state.onError = { [weak self] in self?.present($0) }',r'        state.onError = { fputs("fixture operation: \($0)\n", stderr) }',1)
    s+='''
extension AppDelegate {
    var diagnosticSidebar: Bool { workspace.sidebarVisible }
    var diagnosticSplit: Double { workspace.baseSplitLeftFraction }
    var diagnosticPDFPages: Int { max(workspace.pdfPreview(in: .left).pageCount, workspace.pdfPreview(in: .right).pageCount) }
    var diagnosticReady: Bool { state.entry != nil && !state.opening }
    var diagnosticPath: String { state.projectPath ?? "" }
    var diagnosticRightTabs: [String] { workspace.baseTabLayout.right.tabs.map { URL(fileURLWithPath: $0).lastPathComponent } }
    var diagnosticSourceReady: Bool { workspace.editor.location.line == 2 }
    func fixtureSeed(_ path: String, secondary: String?, isFullscreen: Bool, frame: CGRect) {
        defaults.set(false, forKey: "live")
        var placements = defaults.dictionary(forKey: "projectWindowPlacements") ?? [:]
        placements[path] = ProjectWindowPlacement(frame: frame, maximized: false, fullscreen: isFullscreen).record
        defaults.set(placements, forKey: "projectWindowPlacements")
        let file = WorkspaceView.sourceTabKey(path)
        let grid = WorkspaceTabLayout(left: .init(tabs: [file], active: file),
                                      right: .init(tabs: [secondary, path].compactMap { $0 }, active: path), focused: .left)
        var view: [String: Any] = ["sidebarVisible": false, "baseSplitLeftFraction": 0.67,
                                   "tabs": [path], "active": path, "line": 2, "column": 4,
                                   "mainEntries": [path, secondary].compactMap { $0 },
                                   "primaryPreviewOrder": [secondary, path].compactMap { $0 }]
        view["baseTabs"] = try? JSONEncoder().encode(grid)
        var saved = defaults.dictionary(forKey: "projectViews") ?? [:]
        saved[path] = view
        defaults.set(saved, forKey: "projectViews")
        _ = defaults.synchronize()
    }
}
'''
    p.write_text(s)
