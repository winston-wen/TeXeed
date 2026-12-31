import Foundation

@main
struct Layouts {
    static func main() throws {
        let root = CommandLine.arguments[1]
        let home = URL(fileURLWithPath: CommandLine.arguments[2])
        let identity = CommandLine.arguments[3]
        precondition(ProjectDirectoryView.identity(root) == identity)
        func session() throws -> ProjectViewSession { try ProjectViewSession(identity: identity, home: home) }
        let first = try session(), other = try session()
        precondition(first.original == nil && other.original == nil)
        let initial = try first.save(["projectRoot": root, "file": root + "/main.tex", "page": 5])
        let stale = try other.save(["projectRoot": root, "page": 8])
        let update = try other.save(["projectRoot": root, "page": 19])
        precondition(initial && !stale && !update)
        let recovered = try PropertyListSerialization.propertyList(from: Data(contentsOf: other.conflict!), format: nil) as! [String: Any]
        let latest = try session()
        precondition(recovered["page"] as? Int == 19 && latest.original?["page"] as? Int == 5)
        let moved = root + "-moved"
        try FileManager.default.moveItem(atPath: root, toPath: moved)
        try FileManager.default.copyItem(atPath: moved, toPath: root)
        do {
            _ = try first.save(["projectRoot": root])
            fatalError("stale layout accepted")
        } catch CocoaError.fileWriteNoPermission {}
        let renamed = ProjectDirectoryView.rebase(latest.original!, from: root, to: moved)
        precondition(renamed["file"] as? String == moved + "/main.tex")
        let success = try latest.save(renamed)
        precondition(success)
        print("PASS layout revision, recovery, rename and cross-language directory identity")
    }
}
