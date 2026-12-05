import Foundation

@main enum VerifyFilenameOrdinal {
    static func main() throws {
        let oracle = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
        var keys: [UInt32: UInt32] = [:]
        var whitespace = Set<UInt32>()
        for line in oracle.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: "\t")
            let code = UInt32(fields[1], radix: 16)!
            if fields[0] == "trim" { whitespace.insert(code) }
            else { keys[code] = UInt32(fields[2], radix: 16)! }
        }

        for code in UInt32(0)...0x10FFFF {
            guard let scalar = Unicode.Scalar(code) else { continue }
            let input = String(scalar)
            let key = FilenameOrdinalSearch.key(input).unicodeScalars
            precondition(key.count == 1 && key.first?.value == keys[code, default: code],
                         "Wrong ordinal key for U+\(String(code, radix: 16))")
            let paddedQuery = input + "x" + input
            let expectedQuery = whitespace.contains(code) ? "x" : paddedQuery
            precondition(FilenameOrdinalSearch.query(paddedQuery).unicodeScalars.elementsEqual(expectedQuery.unicodeScalars),
                         "Wrong query trim for U+\(String(code, radix: 16))")
        }
        print("Verified \(keys.count) ordinal alias scalars and \(whitespace.count) trim characters")
    }
}
