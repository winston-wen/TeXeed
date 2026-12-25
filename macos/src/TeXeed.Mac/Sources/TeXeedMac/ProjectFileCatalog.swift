import Foundation

struct ProjectFileCatalog: Sendable {
    enum Kind: Sendable { case file, directory, linkedDirectory }

    struct Request: Sendable {
        let root: String
        let knownFiles: [String]
    }

    private static let resourceKeys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
    let files: [String]
    let directories: Set<String>
    let filesByParent: [String: [String]]
    let directoriesByParent: [String: [String]]
    private let filePaths: Set<String>
    private let linkedDirectories: Set<String>

    static func read(_ request: Request) throws -> ProjectFileCatalog {
        let base = URL(fileURLWithPath: request.root, isDirectory: true).resolvingSymlinksInPath()
        let prefix = base.path.hasSuffix("/") ? base.path : base.path + "/"
        var files = Set(request.knownFiles)
        var unscannedFiles = files
        var directories = Set<String>()
        var linkedDirectories = Set<String>()
        if let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: Array(resourceKeys),
                                                       options: [.skipsPackageDescendants], errorHandler: { _, _ in true }) {
            while let file = walker.nextObject() as? URL {
                try Task.checkCancellation()
                let path = file.path.hasPrefix(prefix) ? file.path : file.standardizedFileURL.path
                guard path.hasPrefix(prefix), let kind = kind(at: file) else { continue }
                let relative = String(path.dropFirst(prefix.count))
                // Opening a document creates this private index. Keep the existing
                // tree unchanged, including other files the user put in .texeed.
                if relative == ".texeed/workspace.json" { continue }
                switch kind {
                case .linkedDirectory:
                    directories.insert(relative)
                    linkedDirectories.insert(relative)
                case .directory:
                    directories.insert(relative)
                case .file:
                    files.insert(relative)
                    unscannedFiles.remove(relative)
                }
            }
        }
        // A loaded dependency cannot supply children for a directory that was replaced by a link.
        for relative in unscannedFiles {
            try Task.checkCancellation()
            let file = base.appendingPathComponent(relative).standardizedFileURL
            if !file.path.hasPrefix(prefix) || !FileManager.default.fileExists(atPath: file.path) ||
                file.resolvingSymlinksInPath().path != file.path {
                files.remove(relative)
            }
        }
        for file in files {
            try Task.checkCancellation()
            var parent = (file as NSString).deletingLastPathComponent
            while !parent.isEmpty, directories.insert(parent).inserted {
                parent = (parent as NSString).deletingLastPathComponent
            }
        }
        if directories.contains(".texeed"), !linkedDirectories.contains(".texeed"),
           !directories.contains(where: { $0.hasPrefix(".texeed/") }),
           !files.contains(where: { $0.hasPrefix(".texeed/") }),
           FileManager.default.fileExists(atPath: prefix + ".texeed/workspace.json") {
            directories.remove(".texeed")
        }
        let orderedFiles = FilenameOrdinalSearch.ordered(files)
        let orderedDirectories = FilenameOrdinalSearch.ordered(directories)
        try Task.checkCancellation()
        return .init(files: orderedFiles, directories: directories,
                     filesByParent: Dictionary(grouping: orderedFiles) { ($0 as NSString).deletingLastPathComponent },
                     directoriesByParent: Dictionary(grouping: orderedDirectories) { ($0 as NSString).deletingLastPathComponent },
                     filePaths: files, linkedDirectories: linkedDirectories)
    }

    func kind(of path: String) -> Kind? {
        if linkedDirectories.contains(path) { return .linkedDirectory }
        if directories.contains(path) { return .directory }
        return filePaths.contains(path) ? .file : nil
    }

    static func kind(at url: URL) -> Kind? {
        guard let info = try? url.resourceValues(forKeys: resourceKeys) else { return nil }
        if info.isSymbolicLink == true {
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &directory), directory.boolValue else { return nil }
            return .linkedDirectory
        }
        return info.isDirectory == true ? .directory : .file
    }
}
