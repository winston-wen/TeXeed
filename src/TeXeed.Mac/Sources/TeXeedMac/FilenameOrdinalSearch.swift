import Foundation

enum FilenameOrdinalSearch {
    private static let whitespace = CharacterSet(charactersIn: FilenameOrdinalData.trimScalars)

    static func query(_ text: String) -> String {
        text.trimmingCharacters(in: whitespace)
    }

    static func key(_ text: some StringProtocol) -> String {
        var result = String.UnicodeScalarView()
        result.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars { result.append(caseKey(scalar)) }
        return String(result)
    }

    static func matches(_ filename: Substring, key queryKey: String) -> Bool {
        // Literal search preserves the original scalar sequence, including combining marks.
        (key(filename) as NSString).range(of: queryKey, options: .literal).location != NSNotFound
    }

    private static func caseKey(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        let code = scalar.value
        if code < 128 {
            return code >= 97 && code <= 122 ? Unicode.Scalar(code - 32)! : scalar
        }

        let ranges = FilenameOrdinalData.nonASCIICases
        var low = 0
        var high = ranges.count
        while low < high {
            let middle = (low + high) / 2
            let range = ranges[middle]
            if code < range.first {
                high = middle
            } else if code > range.last {
                low = middle + 1
            } else {
                guard (code - range.first).isMultiple(of: range.stride) else { return scalar }
                return Unicode.Scalar(UInt32(Int32(code) + range.delta))!
            }
        }
        return scalar
    }
}
