import AppKit

@MainActor enum MarkdownPictureTransfer {
    static let types: [NSPasteboard.PasteboardType] = [.fileURL, .html, .png, .tiff]
    static let dragTypes: [NSPasteboard.PasteboardType] = [.fileURL, .texeedProjectFile]

    static func files(_ board: NSPasteboard) -> [URL]? {
        guard let items = board.pasteboardItems, !items.isEmpty else { return nil }
        var files = [URL]()
        for item in items {
            let file: URL
            if let path = item.string(forType: .texeedProjectFile), path.hasPrefix("/") {
                file = URL(fileURLWithPath: path)
            } else if let raw = item.string(forType: .fileURL), let url = URL(string: raw),
                      url.isFileURL, url.host?.isEmpty != false || url.host == "localhost", url.path.hasPrefix("/") {
                file = url
            } else { return nil }
            guard ["png","jpg","jpeg","bmp","gif","tif","tiff","ico","svg"].contains(file.pathExtension.lowercased()) else { return nil }
            files.append(file)
        }
        return files
    }

    static func references(_ files: [URL]) -> [String]? {
        var result = [String]()
        for url in files {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
            let name = url.deletingPathExtension().lastPathComponent
                .replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
                .replacingOccurrences(of: "'", with: "&#39;").replacingOccurrences(of: "[", with: "&#91;")
                .replacingOccurrences(of: "]", with: "&#93;").replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
            let path = url.absoluteString.replacingOccurrences(of: "(", with: "%28")
                .replacingOccurrences(of: ")", with: "%29").replacingOccurrences(of: "&", with: "%26")
                .replacingOccurrences(of: "[", with: "%5B").replacingOccurrences(of: "]", with: "%5D")
            result.append("![\(name)](\(path))")
        }
        return result
    }

    // Hold the directory open across creation and cleanup. A replaced assets
    // symlink must never redirect a clipboard write into another directory.
    static func save(_ png: Data, beside source: String) throws -> String {
        let folder = URL(fileURLWithPath: source).deletingLastPathComponent().appendingPathComponent("assets")
        guard mkdir(folder.path, 0o755) == 0 || errno == EEXIST else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let directory = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { close(directory) }
        let name = "image-" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "") + ".png"
        let fd = openat(directory, name, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o644)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: png)
            try handle.close()
        } catch {
            unlinkat(directory, name, 0)
            throw error
        }
        return "![图片](assets/\(name))"
    }
}

extension MarkdownEditorLayout {
    func allowsRichPaste(_ selection: NSRange, source: NSString, dropping: Bool) -> Bool {
        let lines = source.lineRange(for: selection)
        for block in blocks where [.code, .math, .table, .thematicBreak, .image].contains(block.kind) {
            if NSIntersectionRange(lines, block.range).length > 0 ||
                NSLocationInRange(NSMaxRange(selection), block.range) { return false }
        }
        if dropping { return true }
        for span in inlines where [.code, .math, .image, .link].contains(span.kind) {
            let start = span.revealStart >= 0 ? span.revealStart : span.start
            let end = start + (span.revealStart >= 0 ? span.revealLength : span.length)
            if (start < selection.location && selection.location < end) ||
                (start < NSMaxRange(selection) && NSMaxRange(selection) < end) { return false }
        }
        return true
    }

    static func pictureParagraphEnd(_ offset: Int, source: NSString, blocks: [Block]) -> Int {
        var boundary = source.length
        let first = source.lineRange(for: NSRange(location: offset, length: 0)).location
        for block in blocks where NSMaxRange(block.range) > first { boundary = min(boundary, block.start) }
        var position = offset, last = offset
        repeat {
            var start = 0, next = 0, end = 0
            source.getLineStart(&start, end: &next, contentsEnd: &end, for: NSRange(location: position, length: 0))
            let row = NSRange(location: start, length: end - start)
            if source.substring(with: row).trimmingCharacters(in: .whitespaces).isEmpty ||
                boundary < end {
                return position == offset ? end : last
            }
            last = end
            position = next
        } while position < source.length
        return last
    }
}
