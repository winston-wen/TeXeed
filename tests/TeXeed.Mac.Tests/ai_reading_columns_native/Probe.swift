import AppKit

@main @MainActor private enum ReadingColumnsProbe {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do {
                let output = try JSONSerialization.data(withJSONObject: try await run(), options: [.sortedKeys])
                print(String(decoding: output, as: UTF8.self))
                exit(0)
            } catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(1)
            }
        }
        app.run()
    }

    static func run() async throws -> [String: Any] {
        let args = CommandLine.arguments
        let window = TeXeedWindow(contentRect: NSRect(x: -1700, y: -1400, width: 876, height: 727),
                                  styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let pane = AIWorkspaceView(frame: .zero)
        pane.applyTheme(dark: args[2] == "dark")
        window.contentView = pane
        window.orderFront(nil)
        let controller = AIWorkspaceController(view: pane, window: window)
        guard let reader = views(pane).compactMap({ $0 as? AIReadingTextView }).first,
              let storage = reader.textStorage, let layout = reader.layoutManager else { throw Failure("Missing reader") }
        let started = ContinuousClock.now, before = heap()
        controller.show(root: args[1], selecting: "root")
        for _ in 0..<300 {
            if reader.string.contains("末段 After。") { break }
            try await Task.sleep(for: .milliseconds(12))
        }
        guard reader.string.contains("末段 After。") else { throw Failure("Missing fixture or its last paragraph") }
        try await Task.sleep(for: .milliseconds(140))
        if args.contains("--edges") {
            var layouts: [[String: Any]] = []
            for width in [876, 629, 628, 876] {
                window.setContentSize(NSSize(width: width, height: 727))
                pane.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(145))
                let text = storage.string as NSString
                let answer = NSUnionRange(text.range(of: "引头 Before。"), text.range(of: "末段 After。"))
                layout.ensureLayout(forCharacterRange: answer)
                var records: [[String: Any]] = []
                var offset = answer.location
                let key = NSAttributedString.Key("TeXeed.AIAnswerColumnParagraph")
                while offset < NSMaxRange(answer) {
                    let row = text.paragraphRange(for: NSRange(location: offset, length: 1))
                    let style = storage.attribute(.paragraphStyle, at: offset, effectiveRange: nil) as? NSParagraphStyle
                    let blocks = style?.textBlocks.compactMap { $0 as? NSTextTableBlock } ?? []
                    let glyph = layout.glyphIndexForCharacter(at: offset)
                    let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                    let pen = layout.location(forGlyphAt: glyph)
                    records.append(["text": text.substring(with: row).trimmingCharacters(in: .newlines),
                                    "x": line.minX + pen.x, "baseline": line.minY + pen.y, "cells": blocks.map(\.startingColumn)])
                    offset = NSMaxRange(row)
                }
                reader.setSelectedRange(answer)
                let clipboard = reader.formattedSelectionForClipboard() ?? text.substring(with: answer)
                var spaces = 0
                storage.enumerateAttribute(key, in: answer) { table, _, _ in if table != nil { spaces += 1 } }
                layouts.append(["width": width, "rows": records, "clipboard": clipboard, "groupRuns": spaces])
            }
            controller.close()
            await controller.finishCleanup()
            return ["edges": layouts]
        }
        let loaded = elapsed(started)
        let labels = ["引头 Before。", "左栏 Alpha 首行。", "左栏 A2。", "右栏 Beta 首行。", "右栏 B2。", "末段 After。"]
        var measurements: [[String: Any]] = []
        var resizeMs: Double = 0
        for width in [876, 652, 651, 650, 630, 629, 628, 560, 450, 876] {
            let resizeStart = ContinuousClock.now
            window.setContentSize(NSSize(width: width, height: 727))
            pane.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(145))
            resizeMs += elapsed(resizeStart)
            let string = storage.string as NSString
            let ranges = labels.map(string.range(of:))
            guard ranges.allSatisfy({$0.location != NSNotFound}) else { throw Failure("Lost fixture text: \(reader.string)") }
            let first = ranges[0]
            let selectionAfterResize = reader.selectedRange().length
            let answer = NSUnionRange(first, ranges[5])
            layout.ensureLayout(forCharacterRange: answer)
            let firstGlyph = layout.glyphIndexForCharacter(at: first.location)
            let baseLine = layout.lineFragmentRect(forGlyphAt: firstGlyph, effectiveRange: nil)
            let baseGlyph = layout.location(forGlyphAt: firstGlyph)
            let origin = NSPoint(x: baseLine.minX + baseGlyph.x - 5, y: baseLine.minY)
            let starts = ranges.enumerated().map { index, range -> [String: Any] in
                let glyph = layout.glyphIndexForCharacter(at: range.location)
                let row = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                let point = layout.location(forGlyphAt: glyph)
                let style = storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
                return ["text": labels[index], "x": row.minX + point.x - origin.x, "baseline": row.minY + point.y - origin.y,
                        "rowHeight": row.height, "blocks": style?.textBlocks.count ?? 0]
            }
            func clipboard(_ range: NSRange) -> String {
                reader.setSelectedRange(range)
                return reader.formattedSelectionForClipboard() ?? string.substring(with: range)
            }
            let group = NSUnionRange(ranges[1], ranges[4])
            let copyColumns = clipboard(group)
            let copyAll = clipboard(answer)
            let hasFences = string.substring(with: answer).contains(":::")
            measurements.append(["width": width, "words": starts, "clipboard": copyAll, "columnsClipboard": copyColumns,
                                 "selectionAfterResize": selectionAfterResize, "visibleFence": hasFences])
        }
        let netHeap = heap() - before
        let controls = views(pane).filter { $0 is NSControl && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.count
        controller.close()
        await controller.finishCleanup()
        return ["captures": measurements, "loadedMs": loaded, "resizeMs": resizeMs, "netHeapBytes": netHeap, "visibleControls": controls]
    }

    static func views(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(views) }
    static func heap() -> Int {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return stats.size_in_use
    }
    static func elapsed(_ start: ContinuousClock.Instant) -> Double {
        let components = (ContinuousClock.now - start).components
        return Double(components.seconds) * 1_000 + Double(components.attoseconds) / 1e15
    }
}
