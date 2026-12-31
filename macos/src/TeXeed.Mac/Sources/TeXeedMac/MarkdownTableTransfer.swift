import AppKit

enum MarkdownTableTransfer {
    private struct Line {
        var start = 0, end = 0, next = 0
        init(_ source: NSString, _ offset: Int) {
            source.getLineStart(&start, end: &next, contentsEnd: &end, for: NSRange(location: offset, length: 0))
        }
    }

    // Take one adjoining separator, retaining the document's final newline.
    static func removal(_ table: MarkdownEditorLayout.Table, in source: NSString) -> NSRange? {
        guard table.range.length > 0, NSMaxRange(table.range) <= source.length,
              source.substring(with: table.range).utf16.elementsEqual(table.source.utf16) else { return nil }
        let first = Line(source, table.start), last = Line(source, NSMaxRange(table.range) - 1)
        guard first.start == table.start, last.end == NSMaxRange(table.range) else { return nil }
        var start = first.start, end = last.end
        let previous = start > 0 ? Line(source, start - 1) : nil
        if last.next > end && (start == 0 || last.next < source.length) {
            let next = Line(source, last.next)
            end = next.start
            if next.start == next.end && (start == 0 || previous?.start == previous?.end) { end = next.next }
        } else if let previous {
            start = previous.start == previous.end && previous.start > 0 ? Line(source, previous.start - 1).end : previous.end
        }
        return NSRange(location: start, length: end - start)
    }

    static func insertion(_ table: String, in source: NSString, range: NSRange) -> MarkdownEdit {
        let first = Line(source, range.location), last = Line(source, NSMaxRange(range))
        let previous = first.start > 0 ? Line(source, first.start - 1) : nil
        let next = last.next > last.end ? Line(source, last.next) : nil
        let delimiter = first.end != first.next ? first : previous
        let nl = delimiter.map { source.substring(with: NSRange(location: $0.end, length: $0.next - $0.end)) } ?? "\n"
        let prefix = range.location != first.start ? nl + nl : previous?.start != previous?.end ? nl : ""
        let suffix = NSMaxRange(range) != last.end ? nl + nl : next?.start != next?.end ? nl : ""
        let text = table.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\n", with: nl)
        return MarkdownEdit(range, prefix + text + suffix, caret: range.location + prefix.utf16.count)
    }

    static func paste(_ value: String, at selection: NSRange, in source: NSString,
                      layout: MarkdownEditorLayout?, parser: MarkdownCellEditor) -> MarkdownEdit? {
        guard value.contains("|"), value.contains(where: \.isNewline), NSMaxRange(selection) <= source.length else { return nil }
        let line = Line(source, selection.location)
        guard NSMaxRange(selection) <= line.end else { return nil }
        var text = value[...]
        while text.last?.isNewline == true { text.removeLast() }
        guard parser.tableCells(String(text)) != nil else { return nil }
        let row = NSRange(location: line.start, length: line.end - line.start)
        if let layout {
            guard !layout.blocks.contains(where: { $0.start <= line.end && NSMaxRange($0.range) > line.start }),
                  !layout.inlines.contains(where: { $0.revealStart < NSMaxRange(selection) &&
                      $0.revealStart + $0.revealLength > selection.location }) else { return nil }
        } else if !parser.allowsTablePaste(in: source as String, line: row, selection: selection) {
            return nil
        }
        let blank = source.substring(with: row).trimmingCharacters(in: .whitespaces).isEmpty
        return insertion(String(text), in: source, range: blank ? row : selection)
    }

    static func move(_ table: MarkdownEditorLayout.Table, in source: NSString, to edge: Int) -> MarkdownEdit? {
        guard let removed = removal(table, in: source), (0...source.length).contains(edge) else { return nil }
        let target = edge == source.length && edge > 0 ? Line(source, edge - 1).end : edge
        let end = NSMaxRange(removed)
        guard target < removed.location || target > end else { return nil }
        let insert = insertion(table.source, in: source, range: NSRange(location: target, length: 0))
        if target < removed.location {
            let gap = source.substring(with: NSRange(location: target, length: removed.location - target))
            return MarkdownEdit(NSRange(location: target, length: end - target), insert.text + gap, caret: insert.caret)
        }
        let gap = source.substring(with: NSRange(location: end, length: target - end))
        return MarkdownEdit(NSRange(location: removed.location, length: target - removed.location),
                            gap + insert.text, caret: insert.caret - removed.length)
    }
}

@MainActor final class MarkdownMoveHandle: NSButton {
    weak var owner: MarkdownNativeTable?
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func mouseDown(with event: NSEvent) { owner?.dragTable(event) }
}
