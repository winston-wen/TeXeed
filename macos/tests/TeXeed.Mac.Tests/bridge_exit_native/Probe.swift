import Foundation

// Invoke the probe itself as a short-lived bridge so cancellation and partial writes
// can be exercised without opening a notebook or starting a model request.
@main
struct Probe {
    static func main() async throws {
        if CommandLine.arguments.count == 1 {
            let data = FileHandle.standardInput.readDataToEndOfFile()
            let request = try JSONSerialization.jsonObject(with: data) as! [String:Any]
            let command = request["command"] as! String
            switch command {
            case "fail":
                FileHandle.standardError.write(Data("bridge diagnostic".utf8))
                exit(17)
            case "wait":
                let marker = URL(fileURLWithPath: request["root"] as! String)
                try Data(String(getpid()).utf8).write(to: marker, options: .atomic)
                sleep(15)
            case "split":
                FileHandle.standardOutput.write(Data(#"{"ok":true,"result":"partial"#.utf8))
                usleep(20_000)
                FileHandle.standardOutput.write(Data(#"-complete"}"#.utf8))
            default:
                FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: ["ok":true,"result":command]))
            }
            return
        }
        let marker = URL(fileURLWithPath: CommandLine.arguments[1])
        let result: String = try await Bridge.required(BridgeRequest("split"))
        precondition(result == "partial-complete")
        do {
            let _: String = try await Bridge.required(BridgeRequest("fail"))
            fatalError("Missing failure")
        } catch let error as BridgeError {
            precondition(error.message == "bridge diagnostic")
        }
        let child = Task<String,Error> {
            var request = BridgeRequest("wait")
            request.root = marker.path
            return try await Bridge.required(request)
        }
        for _ in 0..<500 where !FileManager.default.fileExists(atPath: marker.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let pid = try String(contentsOf: marker, encoding: .utf8)
        let start = ContinuousClock.now
        child.cancel()
        do {
            _ = try await child.value
            fatalError("Cancelled operation returned a response")
        } catch {
            // An empty response may surface the child's termination status.
            precondition(error is CancellationError || error is BridgeError)
        }
        precondition(start.duration(to: .now) < .seconds(3))
        precondition(kill(pid_t(pid)!, 0) == -1 && errno == ESRCH)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<16 {
                group.addTask {
                    let output: String = try await Bridge.required(BridgeRequest(String(i)))
                    precondition(output == String(i))
                }
            }
            try await group.waitForAll()
        }
        print("PASS complete response, error, cancellation, concurrent short-lived children")
    }
}
