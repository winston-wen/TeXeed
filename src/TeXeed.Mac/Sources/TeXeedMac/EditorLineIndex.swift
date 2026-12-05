import Foundation

enum EditorLineIndex {
    static func starts(in source: NSString) -> [Int] {
        var starts = [0]
        var offset = 0
        while offset < source.length {
            var end = 0
            var contentsEnd = 0
            source.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: offset, length: 0))
            if end > contentsEnd { starts.append(end) }
            offset = end
        }
        return starts
    }

    static func line(at offset: Int, starts: [Int]) -> Int {
        var lower = 0
        var upper = starts.count
        while upper - lower > 1 {
            let middle = (lower + upper) / 2
            if starts[middle] <= offset { lower = middle } else { upper = middle }
        }
        return lower
    }
}
