import AppKit

@main @MainActor enum ReadingEmojiPerformance {
    static func main() throws {
        _ = NSApplication.shared
        let font = AIReadingTypography.body
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = 28.125
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.textColor, .paragraphStyle: paragraph]
        var data: [String:[String:Double]] = [:]
        for (name, emoji) in [("prose", false), ("mixed", true)] {
            let samples = (1...160).map { i in
                "\(i) 中英混排 Ag0，\(emoji ? "💬 🗨️ 👩🏽‍💻 😀 🇨🇳 ©️ " : "")把字形和结论放在同一行。\n"
            }
            let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 510, height: 720))
            let before = heap(), start = ProcessInfo.processInfo.systemUptime
            let buffer = NSMutableAttributedString()
            for sample in samples {
                buffer.append(AIReadingTypography.chatText(sample, attributes: attributes))
            }
            view.textStorage?.setAttributedString(buffer)
            if let container = view.textContainer { view.layoutManager?.ensureLayout(for: container) }
            let layout = clock(since: start)
            RunLoop.main.run(until: Date().addingTimeInterval(0.035))
            if let container = view.textContainer { view.layoutManager?.ensureLayout(for: container) }
            data[name] = ["layoutMs":layout, "settledMs":clock(since: start), "liveBytes":Double(heap() - before),
                          "controls":1, "glyphs":Double(view.layoutManager?.numberOfGlyphs ?? 0)]
        }
        print(String(decoding: try JSONSerialization.data(withJSONObject: data, options: .sortedKeys), as: UTF8.self))
    }

    static func clock(since start: TimeInterval) -> Double { (ProcessInfo.processInfo.systemUptime - start) * 1000 }

    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }
}
