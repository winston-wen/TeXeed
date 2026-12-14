import AppKit

@main @MainActor private enum LegacyAnchorProbe {
    struct Target: Decodable { let id: String; let kind: String; let origin: String; let target: String }
    struct Failure: LocalizedError {
        var errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do {
                let value = try await run()
                print(String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self))
                exit(0)
            } catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(1)
            }
        }
        app.run()
    }

    static func run() async throws -> [String: Any] {
        let arguments = CommandLine.arguments
        let targets = try JSONDecoder().decode([Target].self, from: Data(contentsOf: URL(fileURLWithPath: arguments[2])))
        let window = TeXeedWindow(contentRect: NSRect(x: -1400, y: -1400, width: 876, height: 720),
                                  styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let pane = AIWorkspaceView(frame: .zero)
        window.contentView = pane
        window.orderBack(nil)
        let controller = AIWorkspaceController(view: pane, window: window)
        let started = ContinuousClock.now
        let memory = heap()
        controller.show(root: arguments[1], selecting: "root")
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        guard let reader = all(pane).compactMap({ $0 as? AIReadingTextView }).first else { throw Failure("No native reader") }
        for _ in 0..<300 {
            if reader.string.contains("末段正文") { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        guard reader.string.contains("末段正文") else { throw Failure("Legacy fixture did not open") }
        var result: [String: [[String: Any]]] = [:]
        var paint: [[String: Any]] = []
        let widths = ProcessInfo.processInfo.environment["TEXEED_ANCHOR_WIDTHS"]?.split(separator: ",").compactMap { Int($0) } ?? [876, 629, 628, 450, 876]
        for (index, width) in widths.enumerated() {
            fputs("resize \(index)-\(width)\n", stderr)
            let began = index == 0 ? started : ContinuousClock.now
            window.setContentSize(NSSize(width: width, height: 720))
            pane.layoutSubtreeIfNeeded()
            fputs("settle \(index)-\(width)\n", stderr)
            try await Task.sleep(for: .milliseconds(300))
            fputs("read \(index)-\(width)\n", stderr)
            pane.layoutSubtreeIfNeeded()
            let controls = all(pane).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
            paint.append(["width": width, "elapsedMs": time(began), "netHeap": heap() - memory, "visibleControls": controls])
            result["\(index)-\(width)"] = targets.map { target in
                let expected = width >= 629 && target.target == "直接子段" ? "hidden" : "source"
                var actual = "hidden"
                var displayed = ""
                if let (view, offset) = pane.fixtureAnchor(id: target.id, kind: target.kind), offset < view.string.utf16.count {
                    let text = view.string as NSString
                    displayed = text.substring(with: text.paragraphRange(for: NSRange(location: offset, length: 1)))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let formula = view.textStorage?.attribute(.texeedFormulaGroup, at: offset, effectiveRange: nil) as? AIFormulaGroup
                    if target.target == "$display$" {
                        actual = formula?.specification.display == true ? "source" : "wrong"
                    } else if displayed.contains(target.target) {
                        actual = "source"
                    } else { actual = "wrong" }
                }
                return ["target": target.target, "origin": target.origin, "kind": target.kind,
                        "expected": expected, "actual": actual, "displayed": displayed]
            }
        }
        controller.close()
        await controller.finishCleanup()
        return ["anchors": result, "paint": paint]
    }

    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return stats.size_in_use
    }

    static func time(_ start: ContinuousClock.Instant) -> Double {
        let span = (ContinuousClock.now - start).components
        return Double(span.seconds) * 1e3 + Double(span.attoseconds) / 1e15
    }
}
