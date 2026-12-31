import Foundation

enum ProjectDirectoryView {
    static func identity(_ root: String) -> String? {
        var info = stat()
        guard stat(root, &info) == 0 else { return nil }
        let birth = info.st_birthtimespec
        return "directory:\(info.st_dev):\(info.st_ino):\(birth.tv_sec):\(birth.tv_nsec)"
    }

    // The view stores absolute paths both as dictionary keys and as source-tab identifiers.
    static func rebase(_ view: [String: Any], from old: String, to root: String) -> [String: Any] {
        guard old != root else { return view }
        func path(_ value: String) -> String {
            for prefix in ["", "texeed://source:"] {
                let base = prefix + old
                if value == base || value.hasPrefix(base + "/") {
                    return prefix + root + value.dropFirst(base.count)
                }
            }
            return value
        }
        func mapped(_ value: Any) -> Any {
            if let text = value as? String { return path(text) }
            if let items = value as? [Any] { return items.map(mapped) }
            if let object = value as? [String: Any] {
                return Dictionary(object.map { (path($0.key), mapped($0.value)) }, uniquingKeysWith: { _, last in last })
            }
            if let data = value as? Data, let object = try? JSONSerialization.jsonObject(with: data),
               let changed = try? JSONSerialization.data(withJSONObject: mapped(object)) { return changed }
            return value
        }
        return view.mapValues(mapped)
    }
}

/// The defaults dictionary remains a compatibility mirror. A per-directory
/// record makes comparing and publishing a layout atomic across app instances.
final class ProjectViewSession {
    private let folder: URL
    private let record: URL
    private let session = UUID().uuidString
    private var revision: String?
    private(set) var original: [String: Any]?
    private(set) var conflict: URL?
    let identity: String

    init(identity: String, home: URL? = nil) throws {
        self.identity = identity
        let user = home ?? ProcessInfo.processInfo.environment["TEXEED_HOME"].flatMap {
            $0.isEmpty ? nil : URL(fileURLWithPath: $0)
        } ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("TeXeed")
        folder = user.appendingPathComponent("reading-history", isDirectory: true)
        record = folder.appendingPathComponent(identity.replacingOccurrences(of: ":", with: "-") + ".plist")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        original = try read()
        revision = original?["viewRevision"] as? String
    }

    private func read() throws -> [String: Any]? {
        do {
            let data = try Data(contentsOf: record)
            guard let value = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  value["directoryIdentity"] as? String == identity, value["viewRevision"] is String else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return value
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    func save(_ snapshot: [String: Any]) throws -> Bool {
        guard let root = snapshot["projectRoot"] as? String, ProjectDirectoryView.identity(root) == identity else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let fd = open(record.path + ".lock", O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw POSIXError(.EWOULDBLOCK) }
        let current = try read()
        let changed = current?["viewRevision"] as? String != revision
        var copy = snapshot
        copy["directoryIdentity"] = identity
        let token = UUID().uuidString
        copy["viewRevision"] = token
        let data = try PropertyListSerialization.data(fromPropertyList: copy, format: .binary, options: 0)
        if changed {
            let conflicts = folder.appendingPathComponent("conflicts", isDirectory: true)
            try FileManager.default.createDirectory(at: conflicts, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let url = conflicts.appendingPathComponent(session + ".plist")
            try data.write(to: url, options: .atomic)
            conflict = url
            return false
        }
        try data.write(to: record, options: .atomic)
        revision = token
        return true
    }
}
