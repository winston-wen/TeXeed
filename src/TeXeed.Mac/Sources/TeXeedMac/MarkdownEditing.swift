import Foundation

/// All offsets are in the document's UTF-16 source, including hidden punctuation.
struct MarkdownEdit {
    let range: NSRange
    let text: String
    let caret: Int
    var listExit: ListExit?

    struct ListExit {
        let offset: Int
        let prefix: String
        let newline: String

        func insertion(_ text: String) -> MarkdownEdit {
            let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            return MarkdownEdit(NSRange(location: offset, length: 0),
                                prefix + newline + prefix + normalized.replacingOccurrences(of: "\n", with: newline + prefix))
        }
    }

    init(_ range: NSRange, _ text: String, caret: Int? = nil) {
        self.range = range
        self.text = text
        self.caret = caret ?? range.location + text.utf16.count
    }
}

struct MarkdownEditing {
    private struct Row {
        let start: Int
        let end: Int
        let next: Int
        private let source: NSString
        var text: String { source.substring(with: range) }
        var range: NSRange { NSRange(location: start, length: end - start) }
        var blank: Bool {
            for index in start..<end {
                let unit = source.character(at: index)
                if unit != 32 && unit != 9 { return false }
            }
            return true
        }

        init(_ source: NSString, _ offset: Int) {
            var a = 0, b = 0, c = 0
            source.getLineStart(&a, end: &c, contentsEnd: &b, for: NSRange(location: offset, length: 0))
            start = a
            end = b
            next = c
            self.source = source
        }
    }

    private struct Item {
        let indent: Int
        let marker: String
        let task: Bool
        let length: Int
        var ordered: Bool { marker.count > 1 }
        var successor: String {
            guard let number = Int(marker.dropLast()) else { return marker }
            return String(number == 999999999 ? 1 : number + 1) + marker.suffix(1)
        }

        init?(_ text: String) {
            // Prefix syntax is ASCII. Avoid initializing ICU and scanning long item bodies.
            let bytes = text.utf8
            var cursor = bytes.startIndex
            func take(_ test: (UInt8) -> Bool) -> Bool {
                guard cursor < bytes.endIndex, test(bytes[cursor]) else { return false }
                bytes.formIndex(after: &cursor)
                return true
            }
            func boundary() -> Bool {
                let first = cursor
                while take({ $0 == 32 || $0 == 9 }) {}
                return cursor != first || cursor == bytes.endIndex
            }
            while take({ $0 == 32 }) {}
            indent = bytes.distance(from: bytes.startIndex, to: cursor)
            let start = cursor
            if !take({ $0 == 45 || $0 == 43 || $0 == 42 }) {
                for _ in 0..<9 { if !take({ (48...57).contains($0) }) { break } }
                guard cursor != start, take({ $0 == 46 || $0 == 41 }) else { return nil }
            }
            marker = String(decoding: bytes[start..<cursor], as: UTF8.self)
            guard boundary() else { return nil }
            let content = cursor
            if take({ $0 == 91 }), take({ $0 == 32 || $0 == 120 || $0 == 88 }), take({ $0 == 93 }), boundary() {
                task = marker.count == 1
            } else {
                cursor = content
                task = false
            }
            length = bytes.distance(from: bytes.startIndex, to: cursor)
        }
    }

    private let source: NSString
    private let selection: NSRange
    private let row: Row
    private let blocks: [MarkdownEditorLayout.Block]
    private var block: MarkdownEditorLayout.Block? { protectedBlock(row) }
    private let newline: String
    private let drafts: MarkdownFenceDrafts
    private let quotedRows: [Int: MarkdownListedQuote]

    init(_ source: NSString, _ selection: NSRange, blocks: [MarkdownEditorLayout.Block], newline: String, drafts: MarkdownFenceDrafts = .init(),
         quotedRows: [Int: MarkdownListedQuote] = [:]) {
        self.quotedRows = quotedRows
        self.source = source
        self.selection = selection
        self.newline = newline
        self.drafts = drafts
        let line = Row(source, selection.location)
        row = line
        self.blocks = blocks
    }

    private func previous(_ line: Row) -> Row? { line.start > 0 ? Row(source, line.start - 1) : nil }
    private func following(_ line: Row) -> Row? { line.next > line.end ? Row(source, line.next) : nil }
    private func spaces(_ count: Int) -> String { String(repeating: " ", count: count) }

    private func protectedBlock(_ line: Row) -> MarkdownEditorLayout.Block? {
        // Atomic blocks do not overlap. Locate the last start no later than this row.
        var lo = 0, hi = blocks.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if blocks[mid].start <= line.end { lo = mid + 1 } else { hi = mid }
        }
        guard lo > 0, NSMaxRange(blocks[lo - 1].range) > line.start else { return nil }
        return blocks[lo - 1]
    }

    private func besideFence(_ line: Row) -> Bool {
        guard !blocks.isEmpty, line.start == line.end else { return false }
        return previous(line).flatMap(protectedBlock)?.kind == .code ||
            following(line).flatMap(protectedBlock)?.kind == .code
    }

    private func separator(_ line: Row) -> Bool {
        guard line.blank, let left = previous(line), let right = following(line),
              !left.blank || !right.blank else { return false }
        return protectedBlock(line) == nil && !besideFence(line)
    }

    // Only the two outside blank lines belong to their neighboring paragraphs.
    // The middle lines remain independent, editable source positions.
    func snappedCaret() -> Int? {
        guard selection.length == 0, separator(row), let left = previous(row), let right = following(row) else { return nil }
        if left.blank || (protectedBlock(left) != nil && !right.blank) { return right.start }
        return left.end
    }

    private func neighbor(back: Bool) -> Row? {
        back ? previous(row) : following(row)
    }

    private func acrossGap(back: Bool) -> Row? {
        guard var target = neighbor(back: back), separator(target) else { return nil }
        repeat {
            guard let next = back ? previous(target) : following(target) else { return nil }
            target = next
        } while separator(target)
        return target
    }

    func crossParagraph(back: Bool) -> Int? {
        guard selection.length == 0, selection.location == (back ? row.start : row.end),
              let target = acrossGap(back: back) else { return nil }
        return back ? target.end : target.start
    }

    func join(back: Bool) -> MarkdownEdit? {
        guard selection.length == 0, selection.location == (back ? row.start : row.end),
              block == nil, let direct = neighbor(back: back), protectedBlock(direct) == nil else { return nil }
        if !back, let first = Item(row.text), let second = Item(direct.text),
           first.task == second.task, first.indent == second.indent, first.marker.last == second.marker.last {
            return MarkdownEdit(NSRange(location: row.end, length: direct.start + second.length - row.end), "")
        }
        if !back, row.text.hasPrefix(">") {
            let prefix = Self.quotePrefix(row.text)
            if Self.quotePrefix(direct.text) == prefix {
                var last = direct
                if direct.text == prefix, let next = following(direct), Self.quotePrefix(next.text) == prefix { last = next }
                return MarkdownEdit(NSRange(location: row.end, length: last.start + prefix.utf16.count - row.end), "")
            }
        }
        guard let other = acrossGap(back: back), protectedBlock(other) == nil else { return nil }
        let left = back ? other : row
        let right = back ? row : other
        var start = left.end
        var end = right.start
        // With several empty paragraphs remove just one and preserve both separators.
        if right.blank, let after = following(right), after.blank && !separator(after) {
            end = direct.start
        } else if left.blank, let prior = previous(left), prior.blank && !separator(prior) {
            start = direct.end
        }
        guard start < end else { return nil }
        return MarkdownEdit(NSRange(location: start, length: end - start), "")
    }

    func insertBesideFence(_ text: String) -> MarkdownEdit? {
        guard !text.isEmpty, selection.length == 0, block == nil, besideFence(row) else { return nil }
        let value = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\n", with: newline)
        let before = previous(row)?.blank == false && !value.hasPrefix(newline) ? newline : ""
        let after = following(row)?.blank == false && !value.hasSuffix(newline) ? newline : ""
        return MarkdownEdit(selection, before + value + after, caret: selection.location + before.utf16.count + value.utf16.count)
    }

    private static func quotePrefix(_ text: String) -> String {
        guard text.drop(while: { $0 == " " }).first == ">" else { return "" }
        let length = container.rangeOfFirstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)).length
        return (text as NSString).substring(to: length)
    }

    func inlineInput(_ pasted: String?, inlines: [MarkdownEditorLayout.Inline]) -> MarkdownEdit? {
        let ends = CharacterSet(charactersIn: "\r\n")
        if let pasted, let first = pasted.unicodeScalars.first, let last = pasted.unicodeScalars.last,
           !ends.contains(first) && !ends.contains(last) { return nil }
        guard block == nil else { return nil }
        for span in inlines {
            if span.start > selection.location { break }
            guard span.kind == .math || (pasted != nil && span.kind == .code),
                  span.revealStart + span.revealLength > NSMaxRange(selection),
                  let body = span.body(in: source), selection.location >= body.location,
                  NSMaxRange(selection) <= NSMaxRange(body) else { continue }
            guard let pasted else { return MarkdownEdit(selection, "\t") }
            let text = pasted.trimmingCharacters(in: ends)
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .replacingOccurrences(of: "\n", with: newline)
            return MarkdownEdit(selection, text)
        }
        return nil
    }

    func indent(outdent: Bool) -> MarkdownEdit? {
        guard block == nil, selection.length == 0, let item = Item(row.text) else { return nil }
        var prior = previous(row)
        var siblings: [Int: Item] = [:]
        var target = item.indent
        var sibling: Item?
        while let line = prior {
            defer { prior = previous(line) }
            guard let parent = Item(line.text) else {
                if !line.blank && !line.text.hasPrefix(" ") { break }
                continue
            }
            if parent.indent > item.indent || outdent && parent.indent == item.indent {
                if siblings[parent.indent] == nil { siblings[parent.indent] = parent }
                continue
            }
            if outdent {
                target = parent.indent
                sibling = parent
            } else if parent.indent == item.indent {
                target += parent.marker.count + 1
                sibling = siblings[target]
            }
            break
        }
        guard target != item.indent else { return MarkdownEdit(selection, "") }
        var marker = item.marker
        if item.ordered {
            if let sibling, sibling.marker.last == marker.last { marker = sibling.successor }
            else { marker = "1" + marker.suffix(1) }
        }
        // Move continuation lines and descendants in the same undo operation.
        let shift = target + marker.count - item.indent - item.marker.count
        var replacement = spaces(target) + marker + row.text.dropFirst(item.indent + item.marker.count)
        var end = row.end
        var next = following(row)
        while let line = next {
            let leading = line.text.prefix { $0 == " " }.count
            if !line.blank && leading <= item.indent { break }
            replacement += source.substring(with: NSRange(location: end, length: line.start - end))
            if !line.text.isEmpty {
                replacement += spaces(max(0, leading + shift)) + line.text.dropFirst(leading)
            }
            end = line.end
            next = following(line)
        }
        return MarkdownEdit(NSRange(location: row.start, length: end - row.start), replacement,
                            caret: max(row.start, selection.location + shift))
    }

    private static let container = try! NSRegularExpression(pattern: #"^(?: {0,3}>[ \t]?)*"#)
    private static let fence = try! NSRegularExpression(pattern: #"^( {0,3})(`{3,}(?!`)|~{3,})(.*)$"#)
    private static let heading = try! NSRegularExpression(pattern: #"^ {0,3}(#{1,6})(?:[ \t]|$)"#)

    // The presentation keeps source offsets current even while the next parse is pending.
    private func splitInline(_ inlines: [MarkdownEditorLayout.Inline], separator: String, soft: Bool) -> MarkdownEdit? {
        var from = selection.location, to = NSMaxRange(selection)
        var low = 0, high = inlines.count
        while low < high {
            let mid = (low + high) / 2
            if inlines[mid].start < row.start { low = mid + 1 } else { high = mid }
        }
        let spans = inlines[low...].prefix { $0.start < row.end }
        func slice(_ a: Int, _ b: Int) -> String { source.substring(with: NSRange(location: a, length: b - a)) }
        var code: MarkdownEditorLayout.Inline?, link: MarkdownEditorLayout.Inline?
        var styled = false
        for span in spans where span.start <= from {
            let end = span.revealStart + span.revealLength
            if span.kind == .link, span.revealStart == span.start - 1, span.revealStart >= row.start,
               from < end, end <= row.end, source.character(at: span.revealStart) == 91 { link = span }
            guard to <= NSMaxRange(span.range) else { continue }
            if span.kind == .code, let body = span.body(in: source), from >= body.location, to <= NSMaxRange(body) {
                code = span
            }
            if [.bold, .italic, .strike, .underline].contains(span.kind) { styled = true }
        }
        guard styled || code != nil || link != nil else { return nil }
        var close = "", reopen = "", head = "", tail = ""
        var leftEdge = from, rightEdge = to, atStart = false
        var padStart: Int?, padEnd: Int?, reference: (Int, String)?
        if let code {
            leftEdge = code.revealStart
            rightEdge = leftEdge + code.revealLength
            guard let body = code.body(in: source) else { return nil }
            let end = NSMaxRange(body)
            let fence = slice(leftEdge, body.location)
            guard end < rightEdge, slice(end, rightEdge) == fence else { return nil }
            atStart = from == body.location && from == to
            if from == body.location { from = leftEdge }
            else {
                close = fence
                if source.character(at: from - 1) == 96 { close = " " + close; padStart = body.location }
            }
            if to == end { to = rightEdge }
            else {
                reopen = fence
                if source.character(at: to) == 96 { reopen += " "; padEnd = end }
            }
        } else if let link {
            let labelEnd = NSMaxRange(link.range), end = link.revealStart + link.revealLength
            if to > labelEnd {
                guard from == to || (from >= labelEnd + 2 && to < end) else { return nil }
                let start = from == to ? end : from
                let text = (from == to ? "" : slice(to, end)) + separator
                return MarkdownEdit(NSRange(location: start, length: end - start), text)
            }
            if from == to {
                for part in spans where (part.kind == .math || part.kind == .image) &&
                    part.start < from && from < NSMaxRange(part.range) && NSMaxRange(part.range) <= labelEnd {
                    from = NSMaxRange(part.range)
                }
                var first = from
                while first > link.start && source.character(at: first - 1) == 92 { first -= 1 }
                if (from - first) % 2 == 1 { from -= 1 }
                to = from
                leftEdge = from
                rightEdge = to
            }
        }
        // Match both hidden ends by their shared reveal range, innermost first.
        for open in spans.reversed() where open.kind == .hidden && open.start == open.revealStart &&
            NSMaxRange(open.range) <= leftEdge {
            let limit = open.start + open.revealLength
            guard limit > rightEdge, limit <= row.end,
                  let last = spans.first(where: { $0.kind == .hidden && $0.start >= rightEdge &&
                      $0.revealStart == open.start && NSMaxRange($0.range) == limit }) else { continue }
            let prefix = source.substring(with: open.range)
            var suffix = source.substring(with: last.range)
            if prefix == "[", suffix == "][]", code == nil || to < last.start {
                let key = slice(NSMaxRange(open.range), last.start)
                suffix = "][" + key + "]"
                reference = (limit - 1, key)
            }
            if NSMaxRange(open.range) == from { from = open.start } else { close += suffix }
            if last.start == to && (prefix != "[" || code != nil) { to = limit } else { reopen = prefix + reopen }
        }
        // Extend the single undoable replacement only when padding or expanding a reference.
        if let start = padStart { head = " " + slice(start, from); from = start }
        if let end = padEnd { tail = slice(to, end) + " "; to = end }
        if let (end, key) = reference, end >= to { tail += slice(to, end) + key; to = end }
        let before = head + close + separator
        let caret = from + before.utf16.count + (atStart || soft ? 0 : reopen.utf16.count)
        return MarkdownEdit(NSRange(location: from, length: to - from), before + reopen + tail, caret: caret)
    }

    // A leading > after the enclosing quote markers can be a TeX relation.
    static func displayPrefixLength(_ source: NSString, opening: Int, body: Int) -> Int {
        let row = Row(source, body)
        let first = Row(source, opening)
        var quotes = first.text.filter { $0 == ">" }.count
        var at = body
        while at < row.end {
            let unit = source.character(at: at)
            if unit == 62 && quotes > 0 { quotes -= 1 }
            else if unit != 32 && unit != 9 { break }
            at += 1
        }
        return at - body
    }

    func completeDisplay(sourceMode: Bool) -> MarkdownEdit? {
        let offset = selection.location
        guard selection.length == 0, offset >= row.start + 2, offset <= row.end, row.end - offset <= 2 else { return nil }
        let last = source.character(at: offset - 1)
        guard last == 36 || last == 91 else { return nil }
        let opening = source.substring(with: NSRange(location: offset - 2, length: 2))
        guard opening == "$$" || opening == "\\[" else { return nil }
        let close = opening == "$$" ? "$$" : "\\]"
        guard offset == row.end || source.substring(with: NSRange(location: offset, length: row.end - offset)) == close else { return nil }
        let before = source.substring(with: NSRange(location: row.start, length: offset - 2 - row.start))
        let quote = sourceMode ? "" : Self.quotePrefix(before)
        let remaining = String(before.dropFirst(quote.count))
        let item = sourceMode ? nil : Item(remaining)
        let leader = item?.length ?? 0
        let indent = remaining.dropFirst(leader)
        guard (!sourceMode || indent.count <= 3), indent.allSatisfy({ $0 == " " }) else { return nil }
        if case let .native(editor) = MarkdownCellEditing.shared,
           let allowed = editor.allowsDisplay(source, row: row.range, nested: !sourceMode) {
            guard allowed else { return nil }
        } else if sourceMode || block != nil { return nil }
        let line = newline + quote + spaces(leader + indent.count)
        return MarkdownEdit(selection, line + line + (offset == row.end ? close : ""), caret: offset + line.utf16.count)
    }

    func enter(soft: Bool, inlines: [MarkdownEditorLayout.Inline] = []) -> MarkdownEdit? {
        if !soft, let completion = completeDisplay(sourceMode: false) { return completion }
        let normal = basicEnter(soft: soft)
        guard !inlines.isEmpty, block == nil, NSMaxRange(selection) <= row.end else { return normal }
        var separator = normal?.text ?? (soft ? newline : newline + newline)
        if let normal, normal.range != selection { return normal }
        if selection.length > 0 && listedQuote == nil {
            let prefix = Self.quotePrefix(row.text)
            if let item = Item((row.text as NSString).substring(from: prefix.utf16.count)),
               selection.location >= row.start + prefix.utf16.count + item.length {
                separator = newline + prefix + (soft ? spaces(item.indent + item.marker.count + 1)
                    : spaces(item.indent) + item.successor + (item.task ? " [ ] " : " "))
            }
        }
        return splitInline(inlines, separator: separator, soft: soft) ?? normal
    }

    private func basicEnter(soft: Bool) -> MarkdownEdit? {
        let block = self.block
        let offset = selection.location
        let finish = NSMaxRange(selection)
        guard finish <= row.end, !row.blank else { return nil }
        let lineText = row.text
        let text = lineText as NSString
        let all = NSRange(location: 0, length: text.length)
        let quote = Self.quotePrefix(lineText)
        let content = text.substring(from: quote.utf16.count)
        let item = Item(content)
        let column = offset - row.start - quote.utf16.count
        if let block, block.kind == .math, row.start > block.start {
            let prefix = text.substring(to: Self.displayPrefixLength(source, opening: block.start, body: row.start))
            if prefix.contains(">"), offset >= row.start + prefix.utf16.count {
                let next = newline + prefix
                return MarkdownEdit(selection, next, caret: offset + next.utf16.count)
            }
        }
        if !soft && selection.length == 0 && block?.kind != .math && block?.kind != .table {
            let leader = item?.length ?? 0
            let body = String(content.dropFirst(leader))
            let indent = body.prefix { $0 == " " }.count
            let prefix = quote + spaces(leader + indent)
            let split = offset < row.end && drafts.contains(row.start + quote.utf16.count + leader + indent)
            let header = split ? (body as NSString).substring(to: max(0, column - leader)) : body
            if offset == row.end || split, body.dropFirst(indent).first == "`" || body.dropFirst(indent).first == "~",
               block == nil || block?.start == row.start + prefix.utf16.count,
               let match = Self.fence.firstMatch(in: header, range: NSRange(location: 0, length: header.utf16.count)) {
                let fence = (body as NSString).substring(with: match.range(at: 2))
                let info = (body as NSString).substring(with: match.range(at: 3))
                if fence.first == "`" && info.contains("`") { return nil }
                if let block, NSMaxRange(block.range) > row.end {
                    let last = Row(source, NSMaxRange(block.range) - 1)
                    if last.text.trimmingCharacters(in: .whitespaces).hasPrefix(fence) { return nil }
                }
                let inner = newline + prefix
                return MarkdownEdit(selection, inner + newline + prefix + fence + (split ? inner : ""), caret: offset + inner.utf16.count)
            }
        }
        guard block == nil else { return nil }
        if let listed = listedQuote, offset >= NSMaxRange(listed.range) {
            return continueQuote(listed, soft: soft)
        }
        if let item, selection.length == 0, column >= item.length {
            if soft { return MarkdownEdit(selection, newline + quote + spaces(item.indent + item.marker.count + 1)) }
            let indent = spaces(item.indent)
            if item.length == content.utf16.count {
                let gap = previous(row)?.blank == false
                let next = following(row)
                if gap && next == nil && quote.isEmpty {
                    var exit = MarkdownEdit(row.range, "")
                    exit.listExit = .init(offset: row.start, prefix: indent, newline: newline)
                    return exit
                }
                let separator = quote.lastIndex(of: ">").map { String(quote[...$0]) } ?? indent
                let before = (gap ? separator + newline : "") + quote + indent
                return MarkdownEdit(row.range, before + (next?.blank == false ? newline + separator : ""),
                                    caret: row.start + before.utf16.count)
            }
            return MarkdownEdit(selection, newline + quote + indent + item.successor + (item.task ? " [ ] " : " "))
        }
        // A continuation belongs to the nearest item at the same content column.
        if item == nil && selection.length == 0 && content.hasPrefix(" ") {
            let indent = content.prefix { $0 == " " }.count
            var prior = previous(row)
            while let line = prior, !line.blank, line.text.hasPrefix(quote) {
                let body = String(line.text.dropFirst(quote.count))
                if let parent = Item(body) {
                    guard indent >= parent.indent + parent.marker.count + 1 else { break }
                    let prefix = soft ? spaces(indent) : spaces(parent.indent) + parent.successor + (parent.task ? " [ ] " : " ")
                    return MarkdownEdit(selection, newline + quote + prefix)
                }
                guard body.prefix(while: { $0 == " " }).count >= indent else { break }
                prior = previous(line)
            }
        }
        // Lazy continuation lines inherit the enclosing quote even without a literal marker.
        if let inherited = quotedRows[row.start], inherited.listed == 0, quote.isEmpty, item == nil {
            return continueQuote(inherited, soft: soft)
        }
        if !soft && !quote.isEmpty && content.isEmpty, let last = quote.lastIndex(of: ">") {
            let outer = String(quote[..<last])
            if let prev = previous(row), prev.text == quote.trimmingCharacters(in: .whitespaces) {
                return MarkdownEdit(NSRange(location: prev.start, length: row.end - prev.start),
                                    outer.trimmingCharacters(in: .whitespaces) + newline + outer)
            }
            return MarkdownEdit(row.range, outer)
        }
        if !quote.isEmpty && column >= 0 {
            let prefix = quote.hasSuffix(">") ? quote + " " : quote
            return MarkdownEdit(selection, soft ? newline + prefix : newline + prefix.dropLast() + newline + prefix)
        }
        guard item == nil, !row.text.hasPrefix("    ") else { return nil }
        if soft {
            if lineText.drop(while: { $0 == " " }).first == "#", let match = Self.heading.firstMatch(in: lineText, range: all) {
                let prefix = finish == row.end ? "" : text.substring(with: match.range(at: 1)) + " "
                return MarkdownEdit(selection, newline + newline + prefix)
            }
            return MarkdownEdit(selection, newline)
        }
        if finish == row.end, let next = following(row), next.blank, following(next)?.blank == true {
            return MarkdownEdit(selection, newline, caret: offset + newline.utf16.count + row.next - row.end)
        }
        if offset == row.start, let prior = previous(row), prior.blank, previous(prior)?.blank == true {
            return MarkdownEdit(selection, newline)
        }
        return MarkdownEdit(selection, newline + newline)
    }
}

/// A newly typed opener cannot borrow a closing delimiter from the next existing
/// code block. Keep the positions in source coordinates, including through undo.
struct MarkdownFenceDrafts {
    private var limits: [Int: Int] = [:]
    private static let header = try! NSRegularExpression(pattern: #"^(?:(?: {0,3}>[ \t]?)*)(?: *(?:[-+*]|[0-9]{1,9}[.)])[ \t]+)? {0,3}(`{3,}|~{3,})"#)

    mutating func changed(in source: NSString, range: NSRange, delta: Int, blocks: [MarkdownEditorLayout.Block]) {
        let oldEnd = NSMaxRange(range) - delta
        if !limits.isEmpty {
            var updated: [Int: Int] = [:]
            for (start, limit) in limits {
                if range.location <= start && start < oldEnd { continue }
                let position = start >= oldEnd ? start + delta : start
                let boundary = limit >= oldEnd ? limit + delta : min(limit, range.location)
                guard position >= 0, position + 3 <= source.length, position < boundary,
                      let marker = Self.marker(source, at: position), marker.location == position else { continue }
                updated[position] = boundary
            }
            limits = updated
        }
        guard range.length > 0, NSMaxRange(range) <= source.length,
              source.character(at: range.location) == 96 || source.character(at: range.location) == 126,
              let marker = Self.marker(source, at: range.location),
              NSIntersectionRange(marker, range).length > 0, limits[marker.location] == nil,
              NSMaxRange(range) <= NSMaxRange(marker),
              !blocks.contains(where: { $0.kind == .code && $0.start < marker.location && NSMaxRange($0.range) > range.location }) else { return }
        let boundary = blocks.first { $0.kind == .code && $0.start >= oldEnd }?.start
        limits[marker.location] = boundary.map { $0 + delta } ?? source.length
    }

    private static func marker(_ source: NSString, at offset: Int) -> NSRange? {
        let line = source.lineRange(for: NSRange(location: offset, length: 0))
        let text = source.substring(with: line)
        guard let match = header.firstMatch(in: text, range: NSRange(location: 0, length: line.length)) else { return nil }
        let span = match.range(at: 1)
        return NSRange(location: line.location + span.location, length: span.length)
    }

    func contains(_ offset: Int) -> Bool { limits[offset] != nil }

    func parserText(_ text: String) -> String {
        guard !limits.isEmpty else { return text }
        let source = text as NSString
        var masked: NSMutableString?
        var closedThrough = -1
        for start in limits.keys.sorted() where start > closedThrough {
            guard start < source.length, let marker = Self.marker(source, at: start) else { continue }
            let line = source.lineRange(for: marker)
            let fence = source.substring(with: marker)
            var position = NSMaxRange(line)
            let limit = min(source.length, limits[start] ?? source.length)
            while position < limit {
                let row = source.lineRange(for: NSRange(location: position, length: 0))
                let body = source.substring(with: row).trimmingCharacters(in: .whitespacesAndNewlines)
                    .drop(while: { $0 == ">" || $0 == " " })
                if NSMaxRange(row) > limit { break }
                if body.hasPrefix(fence) && body.allSatisfy({ $0 == fence.first }) {
                    closedThrough = position
                    break
                }
                position = NSMaxRange(row)
            }
            if closedThrough >= start { continue }
            if masked == nil { masked = NSMutableString(string: text) }
            masked?.replaceCharacters(in: marker, with: String(repeating: "x", count: marker.length))
        }
        return masked as String? ?? text
    }
}

extension MarkdownEditing {
    struct PairEdit {
        let replacement: String?
        let result: NSRange
    }

    static func fenceContinuation(_ lead: String) -> String {
        String(lead.map { $0 == ">" || $0 == "\t" ? $0 : " " })
    }

    static func fenceCut(_ source: NSString, at start: Int, prefix: String) -> Int {
        var i = start
        for unit in prefix.utf16 {
            if unit == 62 {
                while i < source.length && [32, 9].contains(source.character(at: i)) { i += 1 }
                guard i < source.length, source.character(at: i) == 62 else { break }
                i += 1
            } else if i < source.length && [32, 9].contains(source.character(at: i)) { i += 1 }
        }
        return i - start
    }

    func insertNestedCode(_ value: String) -> MarkdownEdit? {
        guard value.contains(where: { $0.isNewline }), let block,
              let (_, prefix) = body(of: block, range: selection), !prefix.isEmpty else { return nil }
        let text = value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\n", with: newline + prefix)
        return MarkdownEdit(selection, text)
    }

    // Fence markers and the language label remain ordinary source text.
    private func body(of fence: MarkdownEditorLayout.Block, range: NSRange) -> (Int, String)? {
        guard fence.kind == .code, fence.level > 0, NSMaxRange(fence.range) <= source.length else { return nil }
        let opening = Row(source, fence.start)
        let closing = Row(source, NSMaxRange(fence.range) - 1)
        guard opening.next <= range.location, NSMaxRange(range) < closing.start else { return nil }
        let lead = source.substring(with: NSRange(location: opening.start, length: fence.start - opening.start))
        let prefix = Self.fenceContinuation(lead)
        guard range.location >= row.start + Self.fenceCut(source, at: row.start, prefix: prefix) else { return nil }
        return (opening.next, prefix)
    }

    private static func closer(_ key: UInt16, language: String?) -> UInt16? {
        switch key {
        case 40: return 41
        case 91: return 93
        case 123: return 125
        case 34, 39: return key
        case 96:
            guard let language, ["js", "javascript", "jsx", "ts", "typescript", "tsx", "json", "go", "sh",
                                  "bash", "shell", "sql"].contains(language.lowercased()) else { return nil }
            return key
        default: return nil
        }
    }

    private func prose(_ range: NSRange, inlines: [MarkdownEditorLayout.Inline], skipping: UInt16? = nil) -> Bool {
        guard block == nil, NSMaxRange(range) <= row.end else { return false }
        let quote = Self.quotePrefix(row.text)
        let content = String(row.text.dropFirst(quote.count))
        let marker = Item(content)?.length ?? 0
        if range.location < row.start + quote.utf16.count + marker && skipping != 93 { return false }
        for item in inlines where item.start < NSMaxRange(range) && NSMaxRange(item.range) > range.location {
            switch item.kind {
            case .bold, .italic, .underline, .strike: continue
            case .task where skipping == 93: continue
            case .image, .hidden:
                if skipping == 41, NSMaxRange(item.range) == range.location + 1,
                   item.kind == .image || source.character(at: item.start) == 93 { continue }
                return false
            default: return false
            }
        }
        return true
    }

    func pair(_ key: UInt16, inlines: [MarkdownEditorLayout.Inline]) -> PairEdit? {
        let offset = selection.location
        let code = block.flatMap { body(of: $0, range: selection) != nil ? $0 : nil }
        let close = Self.closer(key, language: code?.value)
        let previous = offset == 0 ? 10 : source.character(at: offset - 1)
        let next = offset == source.length ? 10 : source.character(at: offset)
        let end = NSRange(location: offset + 1, length: selection.length)
        if selection.length > 0 {
            guard let close, code != nil || prose(selection, inlines: inlines) else { return nil }
            let wrapped = String(UnicodeScalar(key)!) + source.substring(with: selection) + String(UnicodeScalar(close)!)
            return PairEdit(replacement: wrapped, result: end)
        }
        let quote = key == close
        if code == nil {
            guard previous != 92, !quote, prose(selection, inlines: inlines, skipping: key) else { return nil }
        }
        if next == key {
            if [41, 93, 125].contains(key) { return PairEdit(replacement: nil, result: end) }
            if quote {
                var inside = false
                var i = row.start
                while i < offset {
                    let c = source.character(at: i)
                    if c == 92 { i += 1 }
                    else if c == key { inside.toggle() }
                    i += 1
                }
                if code?.value?.isEmpty != false || inside { return PairEdit(replacement: nil, result: end) }
            }
        }
        guard let close else { return nil }
        if quote {
            func word(_ unit: UInt16) -> Bool {
                unit == 95 || UnicodeScalar(unit).map(CharacterSet.alphanumerics.contains) == true
            }
            if previous == key || word(previous) || word(next) { return nil }
        } else if UnicodeScalar(next).map(CharacterSet.whitespacesAndNewlines.contains) != true {
            let allowed: [UInt16] = code == nil ? [40, 91, 123, 41, 93, 125, 62] : [41, 93, 125, 62, 58, 59, 34, 39]
            guard allowed.contains(next) else { return nil }
        }
        return PairEdit(replacement: String(decoding: [key, close], as: UTF16.self), result: end)
    }

    func removePair(inlines: [MarkdownEditorLayout.Inline]) -> MarkdownEdit? {
        let offset = selection.location
        guard selection.length == 0, offset > row.start, offset < row.end else { return nil }
        let key = source.character(at: offset - 1)
        let range = NSRange(location: offset - 1, length: 2)
        guard let close = Self.closer(key, language: block?.value), close == source.character(at: offset) else { return nil }
        if let block {
            guard body(of: block, range: range) != nil else { return nil }
        } else {
            guard key != close, (offset < 2 || source.character(at: offset - 2) != 92),
                  prose(range, inlines: inlines) else { return nil }
        }
        return MarkdownEdit(range, "")
    }

    func codeReturn(editor: MarkdownCellEditor?) -> MarkdownEdit? {
        guard let block, let (first, prefix) = body(of: block, range: selection) else { return nil }
        let start = selection.location
        let end = NSMaxRange(selection)
        let last = end <= row.end ? row : Row(source, end)
        var rest = end
        while rest < last.end && [32, 9].contains(source.character(at: rest)) { rest += 1 }
        let next = rest < last.end ? source.character(at: rest) : 0
        let pair = start == end && ((next == 125 && source.character(at: start - 1) == 123) ||
                                     (next == 93 && source.character(at: start - 1) == 91)) && rest == end
        let content = row.start + Self.fenceCut(source, at: row.start, prefix: prefix)
        var leading = content
        var columns = 0
        while leading < start {
            let unit = source.character(at: leading)
            guard unit == 32 || unit == 9 else { break }
            columns += unit == 9 ? 4 - columns % 4 : 1
            leading += 1
        }
        var inner = source.substring(with: NSRange(location: content, length: leading - content))
        var outer = inner
        let local = start - first > 32768
        let from = local ? row.start : first
        if let editor, let language = block.value, !language.isEmpty, start - from <= 32768 {
            var context = source.substring(with: NSRange(location: from, length: start - from))
            if !prefix.isEmpty {
                context = context.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: .newlines).map {
                    String($0.dropFirst(Self.fenceCut($0 as NSString, at: 0, prefix: prefix)))
                }.joined(separator: "\n")
            }
            if let result = editor.codeIndent(language: language, context: context, columns: columns,
                                               pair: pair, next: next, local: local) {
                inner = spaces(result.inner)
                outer = spaces(result.outer)
            }
        }
        let line = newline + prefix + inner
        return MarkdownEdit(NSRange(location: start, length: rest - start), line + (pair ? newline + prefix + outer : ""),
                            caret: start + line.utf16.count)
    }
}

// Block pastes preserve the unselected suffix. A standalone listing can sit
// after that suffix while the insertion point stays in the original sentence.
extension MarkdownEditing {
    func htmlPaste(_ text: String, edges: MarkdownCellEditor.HTML.Blocks?, layout: MarkdownEditorLayout) -> MarkdownEdit? {
        let value = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\n", with: newline)
        guard let edges else { return insertBesideFence(value) ?? MarkdownEdit(selection, value) }
        let start = selection.location, end = NSMaxRange(selection)
        let last = Row(source, end)
        let suffix = source.substring(with: NSRange(location: end, length: last.end - end))
        let right = end < last.end
        let gap = newline + newline
        func throughEnd(_ offset: Int) -> NSRange { NSRange(location: offset, length: last.end - offset) }
        func fenceWidth(_ code: String) -> Int {
            guard let first = code.utf8.first else { return 0 }
            return code.utf8.prefix(while: { $0 == first }).count
        }
        if let web = edges.web {
            guard !layout.blocks.contains(where: {
                [.listItem, .quote, .heading].contains($0.kind) &&
                    (NSLocationInRange(start, $0.range) || NSLocationInRange(end, $0.range))
            }) else { return nil }
            var inline = value, detached: String?
            if start > row.start {
                if web.first.hasPrefix("h"), let level = Int(web.first.dropFirst()) {
                    inline = String(value.dropFirst(level + 1))
                } else if web.first == "blockquote" {
                    let divider = newline + ">" + newline
                    let boundary = [value.range(of: gap), value.range(of: divider)].compactMap { $0 }.min { $0.lowerBound < $1.lowerBound }
                    let head = value[..<(boundary?.lowerBound ?? value.endIndex)].dropFirst(2)
                    inline = head.replacingOccurrences(of: newline + "> ", with: newline)
                    if let boundary {
                        let rest = String(value[boundary.upperBound...])
                        if edges.only && value[boundary] == divider { detached = rest }
                        else { inline += gap + rest }
                    }
                } else if edges.first {
                    if edges.only { inline = ""; detached = value }
                    else { inline = gap + value }
                }
            }
            var caret = start + inline.utf16.count
            if let detached { return MarkdownEdit(throughEnd(start), inline + suffix + gap + detached, caret: caret) }
            if right && edges.last { inline += gap }
            if web.last == "pre" {
                if right { caret += gap.utf16.count }
                else {
                    let size = web.codeLength + (newline.utf16.count - 1) * web.codeBreaks
                    guard size <= inline.utf16.count else { return nil }
                    caret -= size
                    caret += fenceWidth((inline as NSString).substring(from: caret - start))
                }
            }
            return MarkdownEdit(selection, inline, caret: caret)
        }

        let listed = start == row.start ? nil : listedQuote
        let quote = listed?.prefix ?? (start == row.start ? "" : Self.quotePrefix(row.text))
        let content = (row.text as NSString).substring(from: quote.utf16.count)
        let item = start == row.start ? nil : Item(content)
        let from = row.start + quote.utf16.count + (item?.length ?? 0)
        guard start >= from else { return nil }
        var at = start, title = 0
        if edges.only, start > from, row.start == last.start,
           layout.blocks.contains(where: { $0.kind == .heading && NSLocationInRange(row.start, $0.range) }) {
            let prefix = source.substring(with: NSRange(location: from, length: start - from))
            if prefix.hasPrefix("#") && prefix.drop(while: { $0 == "#" }).allSatisfy({ $0 == " " || $0 == "\t" }) {
                if !right { at = from } else { title = start - from }
            }
        }
        let left = at > from + title
        if edges.only, let one = edges.singleLine, left { return MarkdownEdit(selection, one) }
        let prefix = listed?.continuation ?? (quote.hasSuffix(">") ? quote + " " : quote)
        let separator = newline + (prefix.lastIndex(of: ">").map { String(prefix[...$0]) } ?? "") + newline
        let width = fenceWidth(value)
        func nested(_ indent: String) -> String? {
            if indent.isEmpty { return value }
            guard value.utf8.filter({ $0 == 10 }).count * indent.utf16.count <= 4_000_000 else { return nil }
            return value.replacingOccurrences(of: newline, with: newline + indent)
        }
        if edges.only, let item, row.start == last.start {
            let marker = left ? item.successor : item.marker
            let opening = prefix + spaces(item.indent) + marker + " "
            let continuation = prefix + spaces(item.indent + marker.count + 1)
            guard var code = nested(continuation) else { return nil }
            if left { code = separator + opening + code }
            else if right { at = row.start; code = opening + code }
            else if item.task { code = newline + continuation + code }
            if right {
                let tail: String
                if item.ordered { tail = spaces(item.indent) + (Item(marker + " ")?.successor ?? marker) + " " }
                else if left { tail = spaces(item.indent) + marker + (item.task ? " [ ] " : " ") }
                else { tail = (content as NSString).substring(to: item.length) }
                code += separator + prefix + tail
            }
            let header = left ? separator + opening : item.task ? newline + continuation : ""
            return MarkdownEdit(NSRange(location: at, length: end - at), code,
                                caret: at + (right ? code.utf16.count : header.utf16.count + width))
        }
        guard var code = nested(prefix) else { return nil }
        if edges.only && (left || right) {
            if left { return MarkdownEdit(throughEnd(at), suffix + separator + prefix + code, caret: at) }
            let heading = source.substring(with: NSRange(location: at - title, length: title))
            return MarkdownEdit(NSRange(location: at - title, length: end - at + title), code + separator + prefix + heading)
        }
        if edges.first && left { code = separator + prefix + code }
        if edges.last && right { code += separator + prefix }
        return MarkdownEdit(NSRange(location: at, length: end - at), code, caret: edges.only ? at + width : nil)
    }
}

extension MarkdownEditing {
    private var listedQuote: MarkdownListedQuote? {
        if let current = quotedRows[row.start] { return current.listed > 0 ? current : nil }
        // A second Return may precede the next Markdig result.
        let text = row.text
        guard text.contains(">") else { return nil }
        if let direct = MarkdownListedQuote.read(text, start: row.start) { return direct }
        guard let prior = previous(row) else { return nil }
        let earlier = previous(prior)
        let parent = quotedRows[prior.start] ?? earlier.flatMap { quotedRows[$0.start] }
        guard let parent, parent.listed > 0, text.hasPrefix(parent.continuation) || text == parent.continuation.dropLast() else { return nil }
        return MarkdownListedQuote.read(text, start: row.start, depth: parent.depth,
                                       listed: parent.listed, lists: parent.lists, inherited: parent.continuation)
    }

    private func continueQuote(_ quote: MarkdownListedQuote, soft: Bool) -> MarkdownEdit {
        let prefix = quote.continuation
        if !soft, selection.location == row.end, selection.length == 0,
           row.text.dropFirst(quote.prefix.count).allSatisfy({ $0 == " " || $0 == "\t" }),
           let last = quote.prefix.lastIndex(of: ">") {
            let outer = String(quote.prefix[..<last])
            if let spacer = previous(row), spacer.text == quote.prefix.dropLast(quote.prefix.last?.isWhitespace == true ? 1 : 0) {
                let blank = previous(spacer)?.text.hasPrefix(outer) == true ? outer : String(outer.reversed().drop(while: { $0 == " " }).reversed())
                return MarkdownEdit(NSRange(location: spacer.start, length: row.end - spacer.start), blank + newline + outer)
            }
            return MarkdownEdit(row.range, outer)
        }
        let blank = prefix.lastIndex(of: ">").map { String(prefix[...$0]) } ?? ""
        return MarkdownEdit(selection, soft ? newline + prefix : newline + blank + newline + prefix)
    }

    var quoteHome: Int? {
        guard block == nil else { return nil }
        if let quote = listedQuote { return NSMaxRange(quote.range) }
        let prefix = Self.quotePrefix(row.text)
        guard !prefix.isEmpty else { return nil }
        let item = Item(String(row.text.dropFirst(prefix.count)))
        return row.start + prefix.utf16.count + (item?.length ?? 0)
    }

    func quoteBackspace() -> MarkdownEdit? {
        guard selection.length == 0, selection.location == quoteHome else { return nil }
        let listed = listedQuote
        let prefix = listed?.prefix ?? Self.quotePrefix(row.text)
        let at = selection.location
        if at > row.start + prefix.utf16.count {
            return MarkdownEdit(NSRange(location: row.start + prefix.utf16.count, length: at - row.start - prefix.utf16.count), "")
        }
        if at == row.end { return basicEnter(soft: false) }
        if let prior = previous(row), !prior.blank, protectedBlock(prior) == nil {
            let earlier = quotedRows[prior.start]?.prefix ?? Self.quotePrefix(prior.text)
            if prior.text.utf16.count > earlier.utf16.count,
               prefix.isEmpty || (!earlier.isEmpty && earlier.filter({ $0 == ">" }).count == prefix.filter({ $0 == ">" }).count &&
                    listed?.marker == nil) {
                return MarkdownEdit(NSRange(location: prior.end, length: at - prior.end), "")
            }
        }
        guard let last = prefix.lastIndex(of: ">") else { return nil }
        let outer = String(prefix[..<last])
        var end = row.end, next = following(row)
        var replacement = outer + String(row.text.dropFirst(prefix.count))
        while let line = next, !line.blank, protectedBlock(line) == nil {
            let child = quotedRows[line.start]?.prefix ?? Self.quotePrefix(line.text)
            guard !child.isEmpty, child.filter({ $0 == ">" }).count == prefix.filter({ $0 == ">" }).count,
                  let index = child.lastIndex(of: ">"), line.text.count > child.count,
                  quotedRows[line.start]?.marker == nil else { break }
            replacement += source.substring(with: NSRange(location: end, length: line.start - end))
            replacement += String(child[..<index]) + String(line.text.dropFirst(child.count))
            end = line.end
            next = following(line)
        }
        return MarkdownEdit(NSRange(location: row.start, length: end - row.start), replacement,
                            caret: row.start + outer.utf16.count)
    }

    func pasteQuoted(_ text: String) -> MarkdownEdit? {
        guard block == nil, NSMaxRange(selection) <= row.end,
              text.utf8.contains(10) || text.utf8.contains(13) else { return nil }
        let prefix: String
        var tail = ""
        if let quote = listedQuote, selection.location >= NSMaxRange(quote.range) {
            prefix = quote.continuation
        } else {
            let quote = Self.quotePrefix(row.text)
            let body = String(row.text.dropFirst(quote.count))
            if !quote.isEmpty, let item = Item(body), selection.location >= row.start + quote.utf16.count + item.length {
                prefix = quote + spaces(item.indent + item.marker.count + 1)
                if NSMaxRange(selection) < row.end {
                    tail = newline + quote + spaces(item.indent) + item.successor + (item.task ? " [ ] " : " ")
                }
            } else if row.end == selection.location, body.allSatisfy({ $0 == " " || $0 == "\t" }), !row.text.isEmpty {
                prefix = row.text
            } else { return nil }
        }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        guard normalized.utf8.filter({ $0 == 10 }).count * prefix.utf16.count <= 4_000_000 else { return nil }
        let value = normalized.replacingOccurrences(of: "\n", with: newline + prefix)
        return MarkdownEdit(selection, value + tail, caret: selection.location + value.utf16.count)
    }
}
