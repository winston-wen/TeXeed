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
