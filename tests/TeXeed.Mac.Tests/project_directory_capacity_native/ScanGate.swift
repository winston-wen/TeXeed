import Foundation

enum NativeDirectoryScanGate {
    private static let lock = NSLock()
    private static var count = 0

    static func pause(root: String) {
        let environment = ProcessInfo.processInfo.environment
        guard root == environment["TEXEED_CAPACITY_GATE_ROOT"],
              let path = environment["TEXEED_CAPACITY_GATE_FOLDER"],
              let requested = environment["TEXEED_CAPACITY_GATE_COUNT"].flatMap(Int.init) else { return }
        lock.lock()
        count += 1
        let step = count
        lock.unlock()
        guard step <= requested else { return }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        try? Data().write(to: url.appendingPathComponent("entered-\(step)"), options: .atomic)
        let release = url.appendingPathComponent("release-\(step)").path
        let limit = Date(timeIntervalSinceNow: 10)
        while !Task.isCancelled, Date() < limit, !FileManager.default.fileExists(atPath: release) {
            Thread.sleep(forTimeInterval: 0.01)
        }
        let outcome = Task.isCancelled ? "cancelled" : FileManager.default.fileExists(atPath: release) ? "released" : "timed-out"
        try? Data().write(to: url.appendingPathComponent("\(outcome)-\(step)"), options: .atomic)
    }
}
