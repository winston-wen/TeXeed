import AppKit

struct AIMentionCandidate: Sendable {
    let path: String
    let label: String
    let isDirectory: Bool

    var token: String { "@" + (label.contains(where: { $0.isWhitespace }) ? "\"" + label + "\"" : label) }

    nonisolated static func list(root: String) -> [Self] {
        let rootURL = URL(fileURLWithPath: root, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        let buildDirectories: Set<String> = ["node_modules", "__pycache__", "bin", "obj", "build", "out", "output", "dist", "target", "texmf-dist", "texmf-var", "texmf-cache"]
        let generated: Set<String> = ["aux", "log", "toc", "out", "bbl", "blg", "bcf", "fls", "fdb_latexmk", "synctex", "gz", "xdv", "dvi", "nav", "snm", "tmp"]
        guard let iterator = FileManager.default.enumerator(at: rootURL, includingPropertiesForKeys: keys,
                                                            options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return [] }
        var result: [Self] = []
        var visited = 0
        for case let item as URL in iterator {
            visited += 1
            guard visited <= 12_000, !Task.isCancelled else { break }
            let level = iterator.level
            if level >= 8 { iterator.skipDescendants() }
            guard let value = try? item.resourceValues(forKeys: Set(keys)), value.isSymbolicLink != true,
                  !item.lastPathComponent.contains("\"") else { iterator.skipDescendants(); continue }
            let directory = value.isDirectory == true
            if directory, buildDirectories.contains(item.lastPathComponent.lowercased()) { iterator.skipDescendants(); continue }
            if !directory, value.isRegularFile != true || generated.contains(item.pathExtension.lowercased()) { continue }
            let relative = item.pathComponents.suffix(level).joined(separator: "/")
            result.append(.init(path: item.path,
                                label: relative + (directory ? "/" : ""),
                                isDirectory: directory))
        }
        return result.sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.label.localizedStandardCompare($1.label) == .orderedAscending
        }
    }
}

@MainActor final class AIMentionPicker: NSView {
    private let choices = NSStackView()
    private var index = 0
    private var candidates: [AIMentionCandidate] = []
    private var height: NSLayoutConstraint?
    var onChoose: ((AIMentionCandidate) -> Void)?

    init() {
        super.init(frame: .zero)
        isHidden = true
        wantsLayer = true
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.cornerRadius = 5
        choices.orientation = .vertical
        choices.spacing = 2
        choices.edgeInsets = NSEdgeInsets(top: 4, left: 5, bottom: 4, right: 5)
        addPinned(choices, to: self)
    }

    required init?(coder: NSCoder) { nil }

    func attach(to host: NSView, above input: NSView) {
        translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(self, positioned: .above, relativeTo: nil)
        let height = heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            bottomAnchor.constraint(equalTo: input.topAnchor, constant: -3),
            leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 10),
            trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -10),
            height
        ])
        self.height = height
    }

    func display(_ candidates: [AIMentionCandidate]) {
        if candidates.map(\.label) == self.candidates.map(\.label), !isHidden { return }
        self.candidates = candidates
        index = 0
        for child in choices.arrangedSubviews { choices.removeArrangedSubview(child); child.removeFromSuperview() }
        for candidate in candidates {
            let button = ActionButton(candidate.label) { [weak self] in self?.choose(candidate) }
            button.alignment = .left
            button.lineBreakMode = .byTruncatingMiddle
            button.toolTip = candidate.label
            choices.addArrangedSubview(button)
            button.heightAnchor.constraint(equalToConstant: 20).isActive = true
            button.widthAnchor.constraint(equalTo: choices.widthAnchor, constant: -10).isActive = true
        }
        height?.constant = CGFloat(max(1, candidates.count) * 22 + 6)
        isHidden = candidates.isEmpty
        styleSelection()
    }

    func dismiss() { isHidden = true }

    func handle(_ event: NSEvent) -> Bool {
        guard !isHidden, !candidates.isEmpty,
              event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return false }
        switch event.keyCode {
        case 36, 48, 76: choose(candidates[index])
        case 53: dismiss()
        case 125: index = min(index + 1, candidates.count - 1); styleSelection()
        case 126: index = max(index - 1, 0); styleSelection()
        default: return false
        }
        return true
    }

    private func choose(_ candidate: AIMentionCandidate) {
        dismiss()
        onChoose?(candidate)
    }

    private func styleSelection() {
        for (i, item) in choices.arrangedSubviews.enumerated() {
            (item as? NSButton)?.contentTintColor = i == index ? .controlAccentColor : .labelColor
        }
    }
}
