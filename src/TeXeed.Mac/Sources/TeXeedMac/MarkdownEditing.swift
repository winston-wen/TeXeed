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
        let text: String
        var range: NSRange { NSRange(location: start, length: end - start) }
        var blank: Bool { text.allSatisfy { $0.isWhitespace } }

        init(_ source: NSString, _ offset: Int) {
            var a = 0, b = 0, c = 0
            source.getLineStart(&a, end: &c, contentsEnd: &b, for: NSRange(location: offset, length: 0))
            start = a
            end = b
            next = c
            text = source.substring(with: NSRange(location: a, length: b - a))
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
    private let block: MarkdownEditorLayout.Block?
    private let newline: String

    init(_ source: NSString, _ selection: NSRange, layout: MarkdownEditorLayout?, newline: String) {
        self.source = source
        self.selection = selection
        self.newline = newline
        let line = Row(source, selection.location)
        row = line
        block = layout?.blocks.first {
            [.math, .code, .table].contains($0.kind) && $0.start <= line.end && NSMaxRange($0.range) > line.start
        }
    }

    private func previous(_ line: Row) -> Row? { line.start > 0 ? Row(source, line.start - 1) : nil }
    private func following(_ line: Row) -> Row? { line.next > line.end ? Row(source, line.next) : nil }
    private func spaces(_ count: Int) -> String { String(repeating: " ", count: count) }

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

    func enter(soft: Bool) -> MarkdownEdit? {
        let offset = selection.location
        let finish = NSMaxRange(selection)
        guard finish <= row.end, !row.blank else { return nil }
        let text = row.text as NSString
        let all = NSRange(location: 0, length: text.length)
        let quoted = row.text.drop(while: { $0 == " " }).first == ">"
        let quote = quoted ? text.substring(to: Self.container.rangeOfFirstMatch(in: row.text, range: all).length) : ""
        let content = text.substring(from: quote.utf16.count)
        let item = Item(content)
        let column = offset - row.start - quote.utf16.count
        if !soft && selection.length == 0 && block?.kind != .math && block?.kind != .table {
            let leader = item?.length ?? 0
            let body = String(content.dropFirst(leader))
            let indent = body.prefix { $0 == " " }.count
            let prefix = quote + spaces(leader + indent)
            if block == nil && indent <= 3 && column == leader + indent + 2 {
                let rest = String(body.dropFirst(indent))
                if ["$$", "$$$$", "\\[", "\\[\\]"].contains(rest) {
                    let close = rest.utf16.count == 2 ? (rest == "$$" ? "$$" : "\\]") : ""
                    let line = newline + prefix
                    return MarkdownEdit(selection, line + line + close, caret: offset + line.utf16.count)
                }
            }
            if offset == row.end, body.dropFirst(indent).first == "`" || body.dropFirst(indent).first == "~",
               block == nil || block?.start == row.start + prefix.utf16.count,
               let match = Self.fence.firstMatch(in: body, range: NSRange(location: 0, length: body.utf16.count)) {
                let fence = (body as NSString).substring(with: match.range(at: 2))
                let info = (body as NSString).substring(with: match.range(at: 3))
                if fence.first == "`" && info.contains("`") { return nil }
                if let block, NSMaxRange(block.range) > row.end {
                    let last = Row(source, NSMaxRange(block.range) - 1)
                    if last.text.trimmingCharacters(in: .whitespaces).hasPrefix(fence) { return nil }
                }
                let inner = newline + (quote.isEmpty && item == nil ? "" : prefix)
                return MarkdownEdit(selection, inner + newline + prefix + fence, caret: offset + inner.utf16.count)
            }
        }
        guard block == nil else { return nil }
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
            if row.text.drop(while: { $0 == " " }).first == "#", let match = Self.heading.firstMatch(in: row.text, range: all) {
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
