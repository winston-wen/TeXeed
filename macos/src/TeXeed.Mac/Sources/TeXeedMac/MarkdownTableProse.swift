import AppKit

/// A body endpoint uses document UTF-16 positions. Cell endpoints stay in editable field coordinates.
@MainActor
final class MarkdownTableProse {
    let source: NSString
    let before: Bool
    let edge: Int
    let limit: Int
    let fromBody: Bool
    let entry: Int
    let nested: Bool
    let continuation: String
    var atTableEdge = false
    var position: Int
    private weak var manager: NSLayoutManager?
    private var painted: NSRange?

    static func prefix(_ text: NSString, line: NSRange) -> String {
        guard line.length > 0 else { return "" }
        switch text.character(at: line.location) {
        case 9, 32, 42, 43, 45, 48...57, 62: break
        default: return ""
        }
        let content = text.substring(with: line)
        guard let range = content.range(of: #"^[ \t]*(?:>[ \t]*)*(?:(?:[-+*]|[0-9]+[.)])[ \t]+(?:\[[xX ]\][ \t]+)?)?"#,
                                        options: .regularExpression) else { return "" }
        return String(content[range])
    }

    /// A quote separator can contain several visible guides but no editable text.
    static func neighbor(_ text: NSString, boundary: Int, before: Bool) -> Int {
        var cursor = boundary
        while before ? cursor > 0 : cursor < text.length {
            let c = text.character(at: before ? cursor - 1 : cursor)
            if c == 13 || c == 10 {
                cursor += before ? -1 : 1
                continue
            }
            guard [9, 32, 62].contains(c) else { break }
            let line = text.lineRange(for: NSRange(location: before ? cursor - 1 : cursor, length: 0))
            let units = text.substring(with: line).utf16
            guard units.contains(62), units.allSatisfy({ [9, 10, 13, 32, 62].contains($0) }) else { break }
            cursor = before ? line.location : NSMaxRange(line)
        }
        return cursor
    }

    init?(view: NSTextView, table: NSRange, blocks: [MarkdownEditorLayout.Block], before: Bool,
          embedded: Bool, anchor: Int? = nil, entry: Int? = nil) {
        let text = view.string as NSString
        let boundary = before ? table.location : NSMaxRange(table)
        guard boundary <= text.length else { return nil }
        var cursor = Self.neighbor(text, boundary: boundary, before: before)
        let limit = before
            ? blocks.last(where: { NSMaxRange($0.range) <= boundary }).map { NSMaxRange($0.range) } ?? 0
            : blocks.first(where: { $0.start >= boundary })?.start ?? text.length
        guard before ? cursor > limit : cursor < limit else { return nil }
        var outer = limit
        while outer != cursor {
            let c = text.character(at: before ? outer : outer - 1)
            if c != 13 && c != 10 { break }
            outer += before ? 1 : -1
        }
        let line = text.lineRange(for: NSRange(location: cursor, length: 0))
        let lead = Self.prefix(text, line: line)
        nested = embedded || !lead.isEmpty
        continuation = lead.isEmpty ? "" : MarkdownEditing.fenceContinuation(lead)
        if nested {
            if before { outer = max(outer, line.location + lead.utf16.count) }
            else {
                cursor += lead.utf16.count
                outer = min(outer, NSMaxRange(line))
                while outer > cursor && [10, 13].contains(text.character(at: outer - 1)) { outer -= 1 }
            }
        }
        let point = anchor ?? cursor
        guard (min(outer, cursor)...max(outer, cursor)).contains(point), before ? outer < cursor : outer > cursor else { return nil }
        self.source = text
        self.manager = view.layoutManager
        self.before = before
        self.limit = outer
        self.edge = cursor
        self.position = point
        // TextKit can step over a hidden quote separator on the way into the table.
        // Retract to an editable offset in the same paragraph, preserving vertical entry positions.
        self.entry = min(max(entry ?? cursor, min(outer, cursor)), max(outer, cursor))
        self.fromBody = anchor != nil
    }

    var selection: NSRange { NSRange(location: min(position, edge), length: abs(position - edge)) }
    var text: String { source.substring(with: selection) }

    func move(to target: Int) {
        position = min(max(target, min(edge, limit)), max(edge, limit))
        highlight()
    }

    func step(back: Bool, word: Bool) {
        guard back ? position > 0 : position < source.length else { return }
        var next = Self.step(source, position, back: back, word: word)
        while next != limit && next != edge && (back ? next > 0 : next < source.length) {
            let c = source.character(at: back ? next - 1 : next)
            if c != 10 && c != 13 { break }
            next += back ? -1 : 1
        }
        move(to: next)
    }

    static func step(_ text: NSString, _ position: Int, back: Bool, word: Bool) -> Int {
        let unit = text.rangeOfComposedCharacterSequence(at: back ? position - 1 : position)
        if !word { return back ? unit.location : NSMaxRange(unit) }
        var offset = position
        if back {
            while offset > 0 && [9, 32].contains(text.character(at: offset - 1)) { offset -= 1 }
            if offset == 0 { return 0 }
        }
        let line = text.lineRange(for: NSRange(location: back ? offset - 1 : offset, length: 0))
        let content = NSAttributedString(string: text.substring(with: line))
        var next = line.location + content.nextWord(from: offset - line.location, forward: !back)
        if !back {
            while next < text.length && [9, 32].contains(text.character(at: next)) { next += 1 }
        }
        return next
    }

    func highlight() {
        clear()
        guard let manager, selection.length > 0, NSMaxRange(selection) <= manager.textStorage?.length ?? 0 else { return }
        manager.addTemporaryAttribute(.backgroundColor, value: NSColor.selectedTextBackgroundColor, forCharacterRange: selection)
        painted = selection
    }

    func clear() {
        if let painted, let manager, NSMaxRange(painted) <= manager.textStorage?.length ?? 0 {
            manager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: painted)
        }
        painted = nil
    }
}
