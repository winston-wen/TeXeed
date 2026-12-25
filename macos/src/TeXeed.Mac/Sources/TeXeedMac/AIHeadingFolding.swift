import Foundation

struct AIAnswerHeading: Decodable, Equatable {
    let key: String
    let level: Int
    let start: Int
    let end: Int
    let titleStart: Int
    let titleLength: Int
    var wideInline: Bool? = nil

    var titleRange: NSRange { NSRange(location: titleStart, length: titleLength) }
}

struct AIHeadingFoldEdit: Encodable {
    let turnId: String
    let key: String
    let revision: String
    let before: Bool
    let after: Bool
}

struct AIHeadingFolding {
    struct Section {
        let heading: AIAnswerHeading
        var end: Int
        var foldable: Bool = true
    }

    let sections: [Section]

    init(_ segment: AIAnswerSegment, wideColumns: Bool = false) {
        let length = segment.text.utf16.count
        let omitted = wideColumns ? (segment.presentation?.columns ?? []).flatMap(\.outsideCells) : []
        var sections: [Section] = []
        var stack: [Int] = []
        for heading in segment.presentation?.headings ?? [] {
            guard (1...6).contains(heading.level), heading.start >= (sections.last?.heading.end ?? 0),
                  heading.start < heading.end, heading.end <= length,
                  heading.titleStart >= heading.start, heading.titleStart <= heading.end,
                  heading.titleLength >= 0, heading.titleLength <= heading.end - heading.titleStart else { continue }
            if omitted.contains(where: { NSLocationInRange(heading.start, $0.range) }) { continue }
            if wideColumns, heading.wideInline == true {
                sections.append(Section(heading: heading, end: heading.end, foldable: false))
                continue
            }
            while let previous = stack.last, sections[previous].heading.level >= heading.level {
                sections[previous].end = heading.start
                stack.removeLast()
            }
            stack.append(sections.count)
            sections.append(Section(heading: heading, end: length))
        }
        self.sections = sections
    }

    func enclosing(_ offset: Int, folded: [String: Bool]) -> [String] {
        sections.compactMap { section in
            section.heading.end <= offset && offset < section.end &&
                folded[section.heading.key] == true ? section.heading.key : nil
        }
    }
}
