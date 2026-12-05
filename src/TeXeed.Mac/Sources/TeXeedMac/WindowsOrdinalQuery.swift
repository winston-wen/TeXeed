import Foundation

struct WindowsOrdinalQuery {
    private enum Comparison {
        case literal(String)
        case ascii
        case scalars([UInt32: UInt32])
    }

    private let comparison: Comparison
    private let needle: [UInt32]
    private let fallback: [Int]

    init?(_ entered: String) {
        let query = FilenameOrdinalSearch.query(entered)
        guard !query.isEmpty else { return nil }
        let key = FilenameOrdinalSearch.key(query)
        let needle = key.unicodeScalars.map(\.value)
        let representatives = Set(needle)
        // Only the case variants of characters in this query can change a match.
        var aliases: [UInt32: UInt32] = [:]
        for range in FilenameOrdinalData.nonASCIICases {
            for value in stride(from: range.first, through: range.last, by: Int(range.stride)) {
                let representative = UInt32(Int32(value) + range.delta)
                if representatives.contains(representative) { aliases[value] = representative }
            }
        }
        self.needle = needle
        if aliases.isEmpty && !needle.contains(where: { (65...90).contains($0) }) {
            comparison = .literal(key)
            fallback = []
            return
        }
        comparison = aliases.isEmpty && needle.allSatisfy { $0 < 128 } ? .ascii : .scalars(aliases)
        // The prefix lengths let a repeated partial match resume without rescanning text.
        var prefix = Array(repeating: 0, count: needle.count)
        var shared = 0
        for index in needle.indices.dropFirst() {
            while shared > 0 && needle[index] != needle[shared] { shared = prefix[shared - 1] }
            if needle[index] == needle[shared] { shared += 1 }
            prefix[index] = shared
        }
        fallback = prefix
    }

    func matches(_ text: String) -> Bool {
        switch comparison {
        case let .literal(key):
            return text.range(of: key, options: .literal) != nil
        case .ascii:
            return contains(text.utf8) { Self.asciiKey(UInt32($0)) }
        case let .scalars(aliases):
            return contains(text.unicodeScalars) { aliases[$0.value] ?? Self.asciiKey($0.value) }
        }
    }

    private static func asciiKey(_ unit: UInt32) -> UInt32 {
        (97...122).contains(unit) ? unit - 32 : unit
    }

    private func contains<Units: Sequence>(_ units: Units, key: (Units.Element) -> UInt32) -> Bool {
        var matched = 0
        for unit in units {
            let representative = key(unit)
            while matched > 0 && needle[matched] != representative { matched = fallback[matched - 1] }
            if needle[matched] == representative {
                matched += 1
                if matched == needle.count { return true }
            }
        }
        return false
    }
}
