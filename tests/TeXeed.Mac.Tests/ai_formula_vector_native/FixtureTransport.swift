import AppKit

struct Palette {
    let editor: NSColor
    let dark: Bool
}

// The isolated math probe has no branch toolbar or source-code runs.
@MainActor enum AIBranchNavigationTypography {
    static func withChineseFallback(_ font: NSFont, light: Bool = false) -> NSFont { font }
}

// Replay the exact two payloads emitted by the published TeX bridge.
struct AIMathSpec: Codable, Hashable {
    let source: String
    let display: Bool
}
struct AIMathSlice: Decodable {
    let left: Double
    let width: Double
}
struct AIMathResult: Decodable {
    let source: String
    let display: Bool
    let asset: String?
    let width: Double
    let height: Double
    let baseline: Double
    let error: String?
    var slices: [AIMathSlice]? = nil
    var specification: AIMathSpec { .init(source: source, display: display) }
}
struct BridgeRequest {
    var command: String
    var mathSpecs: [AIMathSpec]?
    init(_ command: String) { self.command = command }
}
enum Bridge {
    struct Payload<T: Decodable>: Decodable { let result: T }
    static func required<T: Decodable>(_ request: BridgeRequest) async throws -> T {
        precondition(request.command == "aiMathAssets")
        let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        return try JSONDecoder().decode(Payload<T>.self, from: Data(contentsOf: dir.appendingPathComponent("assets.json"))).result
    }
}
