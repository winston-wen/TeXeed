import AppKit
import Darwin

@MainActor private final class LiveWindow: TeXeedWindow {
    override var isKeyWindow: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@main @MainActor private enum Probe {
    struct Failure: LocalizedError { let errorDescription: String? }
    static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        Task {
            do {
                let json = try JSONSerialization.data(withJSONObject: await run(), options: [.sortedKeys])
                print(String(decoding: json, as: UTF8.self))
                exit(0)
            } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
        }
        NSApp.run()
    }

    static func run() async throws -> [String: Any] {
        let control = CommandLine.arguments.contains("--record")
        let window = LiveWindow(contentRect: NSRect(x: -4000, y: 90, width: 876, height: 727),
                                styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        let surface = NSView(frame: NSRect(x: 0, y: 0, width: 876, height: 727))
        let view = AIWorkspaceView(frame: surface.bounds)
        window.contentView = surface
        surface.addSubview(view)
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        let notebook = try JSONDecoder().decode(AINotebook.self, from: Data("""
          {"activeConversationId":"fixture","conversations":[{"id":"fixture","title":"合成实测","draft":"","turns":[],"permission":"readOnly","references":[],"attachments":[],"children":[]}]}
          """.utf8))
        view.show(notebook)
        let reader = try need(all(view).compactMap { $0 as? AIReadingTextView }.first, "reading document")
        let scroll = try need(reader.enclosingScrollView, "reading viewport")
        func status() -> NSView? {
            all(view).first { $0.accessibilityIdentifier() == "TeXeed.AI.LiveReplyStatus" && !$0.isHiddenOrHasHiddenAncestor }
        }
        func phase(_ value: String) { view.receive(.init(event: "status", id: nil, text: value, append: nil, reset: nil)) }
        func settle() async throws {
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(110))
            view.layoutSubtreeIfNeeded()
        }
        func rect(_ leaf: NSView) -> [CGFloat] {
            let b = leaf.convert(leaf.bounds, to: view)
            return [b.minX, view.isFlipped ? b.minY : view.bounds.height - b.maxY, b.width, b.height]
        }
        try await settle()
        let idleClip = rect(scroll.contentView)
        view.setActivity("等待 AI 响应", sending: true, pending: "开始流式试验。")
        let accepted = try JSONDecoder().decode(AIQuestionCheckpoint.self, from: Data("""
          {"text":"开始流式试验。","containsReferences":false,"sentTime":"2026-12-07 06:00:00 发送"}
          """.utf8))
        view.acceptLiveTurn("fixture-reply", question: accepted)
        try await settle()
        let waiting = status()
        let waitingBox = waiting.map(rect)
        let waitingClip = rect(scroll.contentView)
        let lamp = waiting?.subviews.first { $0.identifier?.rawValue == "TeXeed.AI.LiveReplyLamp" }
        let waitingLamp = lamp.map(rect)
        if !control {
            let frame = try need(waitingBox, "in-turn live reply status")
            let glow = try need(waitingLamp, "real vector lamp")
            try check(frame[0] == 56 && abs(frame[1] - 109.913) < 0.9 &&
                      abs(frame[2] - 802) < 0.55 && abs(frame[3] - 43.5) < 0.1, "Wrong status frame \(frame)")
            try check(abs(glow[0] - 134.667) < 0.2 && abs(glow[1] - frame[1] - 9.407) < 0.2 &&
                      glow[2] == 13 && glow[3] == 13, "Lamp is off the actual ink axis: \(glow)")
            try check(waiting?.superview === reader && waitingClip == idleClip, "Waiting displaced the reader or lived outside it")
            try check((waiting?.accessibilityValue() as? String) == "等待 AI 响应", "Waiting state mislabeled")
            let sent = try need(all(view).first { $0.accessibilityIdentifier() == "TeXeed.AI.LiveSentStamp" }, "actual sent timestamp")
            try check(sent.accessibilityValue() as? String == "2026-12-07 06:00:00 发送" &&
                      abs(rect(sent)[1] - 83.413) < 0.9, "Sent timestamp not attached to the accepted question: \(rect(sent))")
        }
        let x = reader.selectedRange(), originY = scroll.contentView.bounds.minY
        let storageLength = reader.textStorage?.length
        let inputStart = ContinuousClock.now, before = heap()
        for n in 0..<20 {
            phase(n.isMultiple(of: 2) ? "正在生成回复" : "1 秒后重试")
        }
        phase("正在生成回复")
        let sync = ms(inputStart)
        try await settle()
        let net = heap() - before
        if !control {
            try check(status() === waiting && waiting?.accessibilityValue() as? String == "正在生成回复",
                      "Phase update replaced the footer or gave it the wrong text")
            try check(reader.selectedRange() == x && scroll.contentView.bounds.minY == originY &&
                      reader.textStorage?.length == storageLength, "Phase update rearranged the conversation")
        }
        view.receive(.init(event: "delta", id: "line", text: "真实收到的正文。\n\n下一段。", append: nil, reset: nil))
        try await settle()
        try check(reader.string.contains("真实收到的正文。"), "Generated text did not enter the reading area")
        if !control {
            try check(status() === waiting && (status().map(rect)?[1] ?? 0) > (waitingBox?[1] ?? 0), "Footer did not follow the response")
        }
        let afterText = status().map(rect)
        let activeControls = all(scroll).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        view.setFrameSize(NSSize(width: 420, height: 727))
        try await settle()
        let original = reader.string
        let phases = ["正在压缩较早会话（1/1）", "正在压缩工作上下文（已完成 0/3）",
                      "正在压缩工作上下文（已完成 0/3） · 第 2 段：网络连接中断，1 秒后重试 · 第 1 次",
                      "正在压缩工作上下文（已完成 1/3）", "正在压缩工作上下文（已完成 2/3）",
                      "正在合并分段摘要（1/1）", "等待 AI 响应", "正在生成回复"]
        var compression = [[[CGFloat]]]()
        let started = ContinuousClock.now, initial = heap()
        var dispatch = 0.0
        for (i, text) in phases.enumerated() {
            let eventStart = ContinuousClock.now
            phase(text)
            dispatch += ms(eventStart)
            try await settle()
            let footer = try need(status(), "compression progress")
            let box = rect(footer), light = rect(try need(lamp, "compression lamp"))
            compression.append([box, light])
            if !control {
                try check(footer === waiting && footer.superview === reader && reader.string == original &&
                          footer.accessibilityValue() as? String == text, "Compression changed the transcript")
                let referenceX: [Int: CGFloat] = [1: 268.65, 2: 202.17, 3: 268.65, 4: 268.65, 6: 134.67]
                if let left = referenceX[i] {
                    try check(abs(light[0] - left) < 0.2, "Compression lamp position at \(i): \(light)")
                }
                try check(abs(box[0] - 56) < 0.5 && abs(box[2] - 346) < 0.5 && abs(box[3] - (i == 2 ? 70 : 43.5)) < 0.5 &&
                          light[0] + light[2] <= box[0] + box[2] + 0.5 &&
                          abs(light[1] - box[1] - (i == 2 ? 26.5 : 0) - 9.407) < 2,
                          "Wrong compression footer or lamp at \(i): \(box) \(light)")
            }
        }
        let elapsed = ms(started), compressionHeap = heap() - initial
        var edges = [[[CGFloat]]]()
        let edgeStart = ContinuousClock.now, edgeHeap = heap()
        let cases: [(CGFloat, Int, CGFloat, CGFloat)] = [
            (300, 3, 268.65, 43.5), (299, 3, 63, 70), (290, 3, 63, 70), (280, 3, 63, 70),
            (300, 2, 102.93, 96.5), (420, 2, 202.17, 70), (560, 2, 63, 70)
        ]
        for (width, index, left, height) in cases {
            view.setFrameSize(NSSize(width: width, height: 727))
            phase(phases[index])
            try await settle()
            let footer = try need(status(), "edge status")
            let box = rect(footer), dot = rect(try need(lamp, "edge lamp"))
            edges.append([box, dot])
            if !control {
                try check(abs(box[0] - 56) < 0.1 && abs(box[2] - width + 74) < 0.1 &&
                          abs(box[3] - height) < 0.1 && abs(dot[0] - left) < 0.1 &&
                          abs(dot[1] - box[1] - height + 33.6) < 0.1 && dot.suffix(2) == [13, 13],
                          "Wrong lamp wrap at \(width): \(box) \(dot)")
            }
            try check(footer === waiting && reader.string == original, "Resize replaced the live turn")
        }
        let edgeTime = ms(edgeStart), edgeBytes = heap() - edgeHeap
        view.setActivity("", sending: false)
        try await settle()
        try check(status() == nil || control, "Completed status left a lamp in the reading area")
        return ["edges": edges, "compression": compression, "idleClip": idleClip, "waitingClip": waitingClip, "waiting": waitingBox as Any? ?? NSNull(),
                "lamp": waitingLamp as Any? ?? NSNull(), "afterText": afterText as Any? ?? NSNull(),
                "measurement": ["edgeMs": edgeTime, "edgeBytes": edgeBytes, "syncPhaseMs": sync, "phaseNetHeap": net,
                                "activeViews": activeControls, "compressionMs": dispatch,
                                "settledMs": elapsed, "compressionNetHeap": compressionHeap]]
    }

    static func need<T>(_ value: T?, _ name: String) throws -> T {
        guard let value else { throw Failure(errorDescription: "Missing " + name) }
        return value
    }
    static func check(_ passed: Bool, _ message: String) throws {
        if !passed { throw Failure(errorDescription: message) }
    }
    static func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
    static func heap() -> Int {
        var s = malloc_statistics_t()
        malloc_zone_statistics(nil, &s)
        return Int(s.size_in_use)
    }
    static func ms(_ start: ContinuousClock.Instant) -> Double {
        let elapsed = start.duration(to: .now).components
        return Double(elapsed.seconds)*1000 + Double(elapsed.attoseconds)/1e15
    }
}
