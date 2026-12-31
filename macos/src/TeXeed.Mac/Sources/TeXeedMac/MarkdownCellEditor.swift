import AppKit

enum MarkdownCellEditing {
    case native(MarkdownCellEditor)
    case bridge
    case unavailable

    static let load = Task.detached(priority: .userInitiated) { shared }
    static let shared: MarkdownCellEditing = {
        let environment = ProcessInfo.processInfo.environment
        let library = "TeXeed.Mac.MarkdownEdit.dylib"
        let bundle = Bundle.main
        if let override = environment["TEXEED_MAC_MARKDOWN_EDIT"] { return loadLibrary(override) }
        if let bundled = bundle.resourceURL?.appendingPathComponent("Runtime/\(library)").path,
           bundle.bundleIdentifier == "TeXeed.Desktop" || FileManager.default.fileExists(atPath: bundled) {
            return loadLibrary(bundled)
        }
        if let bridge = environment["TEXEED_MAC_BRIDGE"] {
            let adjacent = URL(fileURLWithPath: bridge).deletingLastPathComponent().appendingPathComponent(library).path
            // External bridge overrides can exercise the older editing protocol.
            return FileManager.default.fileExists(atPath: adjacent) ? loadLibrary(adjacent) : .bridge
        }
        return .unavailable
    }()

    private static func loadLibrary(_ path: String) -> MarkdownCellEditing {
        guard let editor = MarkdownCellEditor(path: path) else { return .unavailable }
        return .native(editor)
    }
}

struct MarkdownCellEditor {
    struct Patch: Decodable {
        struct Replacement: Decodable {
            let start: Int
            let length: Int
            let text: String
            var range: NSRange { NSRange(location: start, length: length) }
        }

        let edit: Replacement
        let cell: MarkdownEditorLayout.Table.Cell
    }

    // Raw values match TableAction in MarkdownTableStructure.cs.
    enum Action: Int32 {
        case insert = -3, completeHeader = -2, snapshot = -1, insertAbove, insertBelow, insertLeft, insertRight, deleteRow, deleteColumn
        case moveRow, moveColumn, alignLeft, alignCenter, alignRight, alignDefault, resize, deleteTable, format
    }

    struct Snapshot: Decodable {
        let source: String
        let row: Int
        let column: Int
        let leading, trailing: String?
        let replaceStart: Int?
        let columns: [String?]
        let rows: [[MarkdownEditorLayout.Table.Cell]]
        let caret: Int?
        struct Selection: Decodable { let first, start, last, end: Int }
        let selection: Selection?

        func table(at start: Int) -> MarkdownEditorLayout.Table {
            .init(start: start, source: source, columns: columns, rows: rows)
        }
    }

    enum RangeOperation: Int32 {
        case replace = 1, pasteHTML, bold, italic, underline

        static func emphasis(_ event: NSEvent) -> Self? {
            guard event.modifierFlags.intersection([.control, .command, .option, .shift]) == .control else { return nil }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "b": return .bold
            case "i": return .italic
            case "u": return .underline
            default: return nil
            }
        }
    }

    struct HTML: Decodable {
        struct Blocks: Decodable {
            struct Web: Decodable {
                let first, last: String
                let codeLength, codeBreaks: Int
            }
            let first, last, only: Bool
            let singleLine: String?
            let web: Web?
        }
        let text: String?
        let mixed: Bool
        let blocks: Blocks?
    }

    private typealias ReadHTML = @convention(c) (UnsafePointer<UInt16>?, Int32, Int32, UnsafeMutablePointer<Int32>) -> UnsafeMutableRawPointer?
    private let readHTML: ReadHTML?

    func importHTML(_ html: String, hasText: Bool) throws -> HTML? {
        guard let readHTML, !html.isEmpty, html.utf16.count <= 4_000_000 else { return nil }
        var count: Int32 = 0
        let result = Array(html.utf16).withUnsafeBufferPointer {
            readHTML($0.baseAddress, Int32($0.count), hasText ? 1 : 0, &count)
        }
        return try decode(result, count: count, as: HTML.self)
    }

    struct Format: Decodable { let text: String; let start, end: Int }
    private typealias FormatLine = @convention(c) (UnsafePointer<UInt16>?, Int32, Int32, Int32, Int32, Int32,
                                                    UnsafeMutablePointer<Int32>) -> UnsafeMutableRawPointer?
    private let format: FormatLine?

    func formatLine(_ line: String, start: Int, end: Int, operation: RangeOperation, segment: Bool) throws -> Format? {
        guard let format, let length = Int32(exactly: line.utf16.count) else { return nil }
        var count: Int32 = 0
        let result = Array(line.utf16).withUnsafeBufferPointer {
            format($0.baseAddress, length, Int32(start), Int32(end), operation.rawValue, segment ? 1 : 0, &count)
        }
        return try decode(result, count: count, as: Format.self)
    }

    private typealias AnchorLine = @convention(c) (UnsafePointer<UInt16>?, Int32, UnsafePointer<UInt16>?, Int32) -> Int32
    private let anchorLine: AnchorLine?

    func anchorTarget(_ source: String, key: String) -> Int? {
        guard let anchorLine, let length = Int32(exactly: source.utf16.count),
              let count = Int32(exactly: key.utf16.count) else { return nil }
        let line = Array(source.utf16).withUnsafeBufferPointer { text in
            Array(key.utf16).withUnsafeBufferPointer { anchorLine(text.baseAddress, length, $0.baseAddress, count) }
        }
        return line > 0 ? Int(line) : nil
    }

    private typealias EquationLine = @convention(c) (UnsafePointer<UInt16>?, Int32, Int32, Int32, Int32) -> Int32
    private let equationLine: EquationLine?

    func referenceTarget(_ source: NSString, range: NSRange, column: Int) -> Int? {
        guard let equationLine, let length = Int32(exactly: source.length),
              source.range(of: "\\", options: .literal, range: range).location != NSNotFound else { return nil }
        let line = Array((source as String).utf16).withUnsafeBufferPointer {
            equationLine($0.baseAddress, length, Int32(range.location), Int32(range.length), Int32(column))
        }
        return line > 0 ? Int(line) : nil
    }

    private typealias DisplayAllowed = @convention(c) (UnsafePointer<UInt16>?, Int32, Int32, Int32, Int32) -> Int32
    private let displayAllowed: DisplayAllowed?

    func allowsDisplay(_ source: NSString, row: NSRange, nested: Bool) -> Bool? {
        guard let displayAllowed, let length = Int32(exactly: source.length) else { return nil }
        return Array((source as String).utf16).withUnsafeBufferPointer {
            displayAllowed($0.baseAddress, length, Int32(row.location), Int32(NSMaxRange(row)), nested ? 1 : 0) == 1
        }
    }

    private typealias Indent = @convention(c) (UnsafePointer<UInt16>?, Int32, UnsafePointer<UInt16>?, Int32,
                                               Int32, Int32, UInt16, Int32, UnsafeMutablePointer<Int32>) -> Int32
    private let indent: Indent?

    func codeIndent(language: String, context: String, columns: Int, pair: Bool, next: UInt16,
                    local: Bool) -> (inner: Int, outer: Int)? {
        guard let indent, language.utf16.count <= 64, context.utf16.count <= 32768 else { return nil }
        var outer: Int32 = 0
        let inner = Array(language.utf16).withUnsafeBufferPointer { token in
            Array(context.utf16).withUnsafeBufferPointer { text in
                indent(token.baseAddress, Int32(token.count), text.baseAddress, Int32(text.count), Int32(columns),
                       pair ? 1 : 0, next, local ? 1 : 0, &outer)
            }
        }
        return inner < 0 ? nil : (Int(inner), Int(outer))
    }

    private typealias RangeEdit = @convention(c) (UnsafePointer<UInt16>?, Int32, Int32, Int32, Int32, Int32, Int32,
                                                  UnsafePointer<UInt16>?, Int32, UnsafeMutablePointer<Int32>) -> UnsafeMutableRawPointer?
    private let rangeEdit: RangeEdit?

    func editRange(_ source: String, first: Int, start: Int, last: Int, end: Int,
                   operation: RangeOperation, value: String) throws -> Snapshot? {
        guard let rangeEdit, let length = Int32(exactly: source.utf16.count),
              let size = Int32(exactly: value.utf16.count) else { throw BridgeError(message: "无法处理表格选区。") }
        var count: Int32 = 0
        let result = Array(source.utf16).withUnsafeBufferPointer { raw in
            Array(value.utf16).withUnsafeBufferPointer { payload in
                rangeEdit(raw.baseAddress, length, Int32(first), Int32(start), Int32(last), Int32(end),
                          operation.rawValue, payload.baseAddress, size, &count)
            }
        }
        return try decode(result, count: count, as: Snapshot.self)
    }

    private typealias Change = @convention(c) (UnsafePointer<UInt16>?, Int32, Int32, Int32, Int32, Int32, Int32,
                                               UnsafeMutablePointer<Int32>) -> UnsafeMutableRawPointer?
    private let change: Change?
    private typealias Edit = @convention(c) (UnsafePointer<UInt16>?, Int32, UnsafePointer<UInt16>?, Int32,
                                              Int32, Int32, Int32, UnsafePointer<UInt16>?, Int32,
                                              UnsafeMutablePointer<Int32>) -> UnsafeMutableRawPointer?
    private typealias Cells = @convention(c) (UnsafePointer<UInt16>?, Int32, UnsafeMutablePointer<Int32>) -> UnsafeMutableRawPointer?
    private typealias Free = @convention(c) (UnsafeMutableRawPointer) -> Void
    private let edit: Edit
    private let cells: Cells
    private let inputRegions: Cells?
    private let blockEdges: Cells?
    private typealias TableDestination = @convention(c) (UnsafePointer<UInt16>?, Int32, Int32, Int32, Int32, Int32) -> Int32
    private let tableDestination: TableDestination?

    func allowsTablePaste(in source: String, line: NSRange, selection: NSRange) -> Bool {
        guard let tableDestination, let length = Int32(exactly: source.utf16.count),
              NSMaxRange(line) <= length, NSMaxRange(selection) <= length else { return false }
        return Array(source.utf16).withUnsafeBufferPointer {
            tableDestination($0.baseAddress, length, Int32(line.location), Int32(NSMaxRange(line)),
                             Int32(selection.location), Int32(NSMaxRange(selection))) == 1
        }
    }

    func mathInputRegions(_ source: String) -> [Int]? {
        guard let inputRegions, let length = Int32(exactly: source.utf16.count) else { return nil }
        var count: Int32 = 0
        let data = Array(source.utf16).withUnsafeBufferPointer { inputRegions($0.baseAddress, length, &count) }
        guard let result = try? decode(data, count: count, as: [Int].self), result.count % 4 == 0 else { return nil }
        return result
    }
    private typealias Selection = @convention(c) (UnsafePointer<UInt16>?, Int32, Int32, Int32, Int32, Int32,
                                                   UnsafeMutablePointer<Int32>) -> UnsafeMutableRawPointer?
    private let selection: Selection?

    func dropEdges(_ source: String) -> [Int]? {
        guard let blockEdges, let length = Int32(exactly: source.utf16.count) else { return nil }
        var count: Int32 = 0
        let data = Array(source.utf16).withUnsafeBufferPointer { blockEdges($0.baseAddress, length, &count) }
        return try? decode(data, count: count, as: [Int].self)
    }

    func sourceSelection(_ table: MarkdownEditorLayout.Table, first: Int, start: Int, last: Int, end: Int) -> NSRange? {
        guard let selection, let length = Int32(exactly: table.source.utf16.count) else { return nil }
        var count: Int32 = 0
        let data = Array(table.source.utf16).withUnsafeBufferPointer {
            selection($0.baseAddress, length, Int32(first), Int32(start), Int32(last), Int32(end), &count)
        }
        guard let pair = try? decode(data, count: count, as: [Int].self), pair.count == 2 else { return nil }
        return NSRange(location: table.start + pair[0], length: pair[1])
    }
    private let release: Free

    fileprivate init?(path: String) {
        guard let library = dlopen(path, RTLD_NOW | RTLD_LOCAL),
              let edit = dlsym(library, "texeed_markdown_edit_known_cell"),
              let cells = dlsym(library, "texeed_markdown_table_cells"),
              let release = dlsym(library, "texeed_markdown_free") else { return nil }
        // The .NET Native AOT runtime remains loaded for the process lifetime.
        self.inputRegions = dlsym(library, "texeed_markdown_input_regions").map { unsafeBitCast($0, to: Cells.self) }
        self.tableDestination = dlsym(library, "texeed_markdown_table_destination").map { unsafeBitCast($0, to: TableDestination.self) }
        self.blockEdges = dlsym(library, "texeed_markdown_block_edges").map { unsafeBitCast($0, to: Cells.self) }
        self.selection = dlsym(library, "texeed_markdown_table_selection").map { unsafeBitCast($0, to: Selection.self) }
        self.readHTML = dlsym(library, "texeed_markdown_read_html").map { unsafeBitCast($0, to: ReadHTML.self) }
        self.format = dlsym(library, "texeed_markdown_format_line").map { unsafeBitCast($0, to: FormatLine.self) }
        self.anchorLine = dlsym(library, "texeed_markdown_anchor_line").map { unsafeBitCast($0, to: AnchorLine.self) }
        self.equationLine = dlsym(library, "texeed_markdown_equation_line").map { unsafeBitCast($0, to: EquationLine.self) }
        self.displayAllowed = dlsym(library, "texeed_markdown_display_allowed").map { unsafeBitCast($0, to: DisplayAllowed.self) }
        self.indent = dlsym(library, "texeed_markdown_code_indent").map { unsafeBitCast($0, to: Indent.self) }
        self.rangeEdit = dlsym(library, "texeed_markdown_table_range").map { unsafeBitCast($0, to: RangeEdit.self) }
        self.change = dlsym(library, "texeed_markdown_table_change").map { unsafeBitCast($0, to: Change.self) }
        self.edit = unsafeBitCast(edit, to: Edit.self)
        self.cells = unsafeBitCast(cells, to: Cells.self)
        self.release = unsafeBitCast(release, to: Free.self)
    }

    func editCell(_ table: MarkdownEditorLayout.Table, row: Int, column: Int, input: String, previous: String) throws -> Patch? {
        let original = Array(table.source.utf16)
        let value = Array(input.utf16)
        let old = Array(previous.utf16)
        guard let originalCount = Int32(exactly: original.count), let inputCount = Int32(exactly: value.count),
              let row = Int32(exactly: row), let column = Int32(exactly: column), let columns = Int32(exactly: table.columns.count),
              let oldCount = Int32(exactly: old.count) else {
            throw BridgeError(message: "表格内容超出单元格编辑范围。")
        }
        var count: Int32 = 0
        let result = original.withUnsafeBufferPointer { source in
            value.withUnsafeBufferPointer { input in
                old.withUnsafeBufferPointer { previous in
                    edit(source.baseAddress, originalCount, input.baseAddress, inputCount, row, column,
                         columns, previous.baseAddress, oldCount, &count)
                }
            }
        }
        return try decode(result, count: count, as: Patch.self)
    }

    func restructure(_ source: String, action: Action = .snapshot, row: Int = 0, column: Int = 0,
                     target: Int = 0, width: Int = 0) -> Snapshot? {
        guard let change, let length = Int32(exactly: source.utf16.count) else { return nil }
        var count: Int32 = 0
        let result = Array(source.utf16).withUnsafeBufferPointer {
            change($0.baseAddress, length, action.rawValue, Int32(row), Int32(column), Int32(target), Int32(width), &count)
        }
        return try? decode(result, count: count, as: Snapshot.self)
    }

    func tableCells(_ source: String) -> [[MarkdownEditorLayout.Table.Cell]]? {
        let original = Array(source.utf16)
        guard let length = Int32(exactly: original.count) else { return nil }
        var count: Int32 = 0
        let result = original.withUnsafeBufferPointer { cells($0.baseAddress, length, &count) }
        return try? decode(result, count: count, as: [[MarkdownEditorLayout.Table.Cell]].self)
    }

    private func decode<Value: Decodable>(_ result: UnsafeMutableRawPointer?, count: Int32, as: Value.Type) throws -> Value? {
        if count == -1 { throw BridgeError(message: "本次修改会改变表格结构，请调整单元格内容。") }
        if count == 0 { return nil }
        guard let result, count > 0 else { throw BridgeError(message: "Markdown 单元格编辑未完成。") }
        defer { release(result) }
        return try JSONDecoder().decode(Value.self, from: Data(bytes: result, count: Int(count)))
    }
}
