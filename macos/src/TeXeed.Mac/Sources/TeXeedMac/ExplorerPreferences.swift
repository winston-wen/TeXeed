import Foundation

struct ExplorerPreferences {
    private struct Priority: Codable {
        var paths: [String]
        enum CodingKeys: String, CodingKey { case paths = "PriorityFiles" }
    }

    let root: URL

    func loadPriority() -> [String] {
        do {
            let path = try settingsFile("explorer.json")
            guard let data = try? read(path, limit: 1024 * 1024) else { return [] }
            let value = try JSONDecoder().decode(Priority.self, from: data)
            var seen: Set<String> = []
            return value.paths.compactMap { relative in
                let cleaned = relative.replacingOccurrences(of: "\\", with: "/")
                guard !cleaned.hasPrefix("/"), !cleaned.contains(":"),
                      let url = readableFile(root.appendingPathComponent(cleaned)),
                      seen.insert(url.path).inserted else { return nil }
                return url.path
            }
        } catch { return [] }
    }

    func writePriority(_ paths: [String]) throws {
        let resolved = paths.compactMap { readableFile(URL(fileURLWithPath: $0)) }
        let relative = resolved.map { String($0.path.dropFirst(prefix.count)) }
        try put(Priority(paths: relative), filename: "explorer.json")
    }

    func loadOrder() -> [SidebarMode] {
        do {
            let path = try settingsFile("sidebar-order.json")
            let data = try read(path, limit: 64 * 1024)
            let saved = try JSONDecoder().decode([String].self, from: data)
            return saved.compactMap { id in SidebarMode.allCases.first { $0.key == id } }
        } catch { return [] }
    }

    func writeOrder(_ order: [SidebarMode]) throws {
        try put(order.map(\.key), filename: "sidebar-order.json")
    }

    func readableFile(_ original: URL) -> URL? {
        let clean = original.standardizedFileURL
        guard clean.path.hasPrefix(prefix),
              let information = try? clean.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              information.isRegularFile == true, information.isSymbolicLink != true else { return nil }
        let physicalRoot = root.resolvingSymlinksInPath().path
        let physicalFile = clean.resolvingSymlinksInPath().path
        let expectedPath = physicalRoot.hasSuffix("/") ? physicalRoot : physicalRoot + "/"
        return physicalFile.hasPrefix(expectedPath) ? clean : nil
    }

    private var prefix: String { root.path.hasSuffix("/") ? root.path : root.path + "/" }

    private func settingsFile(_ name: String) throws -> URL {
        let directory = root.appendingPathComponent(".texeed", isDirectory: true)
        let file = directory.appendingPathComponent(name)
        for url in [directory, file] {
            if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                throw BridgeError(message: "项目文件列表设置不能位于符号链接中。")
            }
        }
        return file
    }

    private func read(_ url: URL, limit: Int) throws -> Data {
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= limit else {
            throw BridgeError(message: "项目文件列表设置过大。")
        }
        return try Data(contentsOf: url)
    }

    private func put<Value: Encodable>(_ value: Value, filename: String) throws {
        let url = try settingsFile(filename)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        try encoder.encode(value).write(to: url, options: .atomic)
    }
}
