import AppKit
import Darwin

@main @MainActor
private enum Probe {
    static func main() throws {
        _ = NSApplication.shared
        let reader = AIReadingTextView(frame: .zero)
        let storage = try need(reader.textStorage, "Missing native text storage")
        if CommandLine.arguments.contains("--clipboard-types") {
            try clipboardTypes(reader, storage: storage, recordBaseline: CommandLine.arguments.contains("--record-types"))
            return
        }
        let output = NSMutableAttributedString()
        var readings: [String: String] = [:]
        #if TEXEED_CLIPBOARD_BASELINE
        let baseline = true
        #else
        let baseline = false
        #endif

        func atom(_ source: String, tex: String, display: Bool = false, snapshot: Bool = false) -> NSAttributedString {
            let spec = AIMathSpec(source: tex, display: display)
            #if TEXEED_CLIPBOARD_BASELINE
            let group = AIFormulaGroup(spec, source: source, wraps: !display)
            #else
            let group = AIFormulaGroup(spec, source: source, clipboardTeX: snapshot ? nil : tex, wraps: !display)
            #endif
            return NSAttributedString(string: "\u{FFFC}", attributes: [.texeedFormulaGroup: group, .texeedFormulaSource: source])
        }

        func body(_ parts: [NSAttributedString]) {
            output.setAttributedString(NSAttributedString())
            for part in parts { output.append(part) }
            storage.setAttributedString(output)
            reader.setSelectedRange(NSRange(location: 0, length: storage.length))
        }

        func text(_ value: String) -> NSAttributedString { NSAttributedString(string: value) }

        func check(_ title: String, before: String, after: String) throws {
            let got = try need(reader.formattedSelectionForClipboard(), title + " fell back to native rich copy")
            guard got == (baseline ? before : after) else { throw Failure("\(title) copied \(String(reflecting: got))") }
            readings[title] = got
        }

        let inline = atom("\\(x\\)", tex: "x")
        body([text("甲"), inline, text("乙\n")])
        try check("cjkInline", before: "甲\\(x\\)乙\n", after: "甲 $x$ 乙\n")
        reader.setSelectedRange(NSRange(location: 1, length: 1))
        try check("formulaOnly", before: "\\(x\\)", after: " $x$ ")
        guard reader.selectedRange() == NSRange(location: 1, length: 1),
              storage.attribute(.texeedFormulaSource, at: 1, effectiveRange: nil) as? String == "\\(x\\)" else {
            throw Failure("Copy changed the native selection or saved citation source")
        }
        body([text("甲  "), atom("$x$", tex: "x"), text("  乙\n")])
        try check("authoredSpaces", before: "甲  $x$  乙\n", after: "甲 $x$ 乙\n")
        body([atom("$x$", tex: "x"), atom("$y$", tex: "y"), text("\n")])
        try check("adjacent", before: "$x$$y$\n", after: " $x$ $y$ \n")
        let display = atom("\\begin{equation}x\\tag{A}\\label{eq}\\end{equation}", tex: "x\\tag{A}\\label{eq}", display: true)
        body([text("前文\n"), display, text("\n后文\n")])
        try check("display", before: "前文\n\\begin{equation}x\\tag{A}\\label{eq}\\end{equation}\n后文\n",
                  after: "前文\n$$\nx\\tag{A}\\label{eq}$$\n后文\n")
        body([atom("$$x^2$$", tex: "x^2", display: true)])
        try check("displayOnly", before: "$$x^2$$", after: "$$\nx^2$$\n")
        body([atom("\\(frozen\\)", tex: "frozen", snapshot: true)])
        try check("storedCitation", before: "\\(frozen\\)", after: "\\(frozen\\)")
        body([text("代码 $x$ 或 \\[y\\]")])
        guard reader.formattedSelectionForClipboard() == nil else { throw Failure("Literal-only copy changed format") }
        readings["literalFallback"] = reader.string

        let wrapped = atom("$a+b+c$", tex: "a+b+c")
        let separator = NSAttributedString(string: "\u{200B}", attributes: wrapped.attributes(at: 0, effectiveRange: nil))
        body([text("首"), wrapped, separator, wrapped, text("尾")])
        reader.setSelectedRange(NSRange(location: 3, length: 1))
        let wrappedSelection = reader.selectedRange()
        try check("wrappedContinuation", before: "$a+b+c$", after: " $a+b+c$ ")
        guard reader.selectedRange() == wrappedSelection else { throw Failure("Copy moved the selection") }

        // Separate repeat occurrences even though the fixture reuses the TeX.
        let fixture: [NSAttributedString] = (0..<40).flatMap { _ in
            [text("甲 "), atom("\\(x\\)", tex: "x"), text(" 乙。\n"),
             atom("$$y$$", tex: "y", display: true), text("\n")]
        }
        body(fixture)
        for _ in 0..<20 { _ = autoreleasepool { reader.formattedSelectionForClipboard() } }
        var startStats = malloc_statistics_t()
        malloc_zone_statistics(nil, &startStats)
        let start = DispatchTime.now().uptimeNanoseconds
        var size = 0
        let repeats = 250
        for _ in 0..<repeats {
            size += autoreleasepool { reader.formattedSelectionForClipboard()?.utf8.count ?? 0 }
        }
        let ns = DispatchTime.now().uptimeNanoseconds - start
        var endStats = malloc_statistics_t()
        malloc_zone_statistics(nil, &endStats)
        guard size > 0 else { throw Failure("No clipboard text serialized") }
        let result: [String: Any] = ["examples": readings, "iterations": repeats, "millisecondsPerCopy": Double(ns) / 1_000_000 / Double(repeats),
                                     "netNativeMallocBytes": endStats.size_in_use - startStats.size_in_use, "visibleControls": 0]
        print(String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), as: UTF8.self))
    }

    private static func clipboardTypes(_ reader: AIReadingTextView, storage: NSTextStorage, recordBaseline: Bool) throws {
        reader.isRichText = true
        reader.isEditable = false
        let value = "甲字\n重点\t乙句"
        storage.setAttributedString(NSAttributedString(string: value, attributes: [.font: NSFont.boldSystemFont(ofSize: 18)]))
        let range = NSRange(location: 0, length: storage.length)
        reader.setSelectedRange(range)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let types = reader.writablePasteboardTypes
        func write() -> Bool { reader.writeSelection(to: board, types: types) }
        guard write(), board.string(forType: .string) == value else { throw Failure("Selection changed while exporting") }
        let published = (board.types ?? []).map(\.rawValue).sorted()
        if !recordBaseline {
            let plainTextAliases = Set([NSPasteboard.PasteboardType.string.rawValue, "NSStringPboardType"])
            guard types == [.string], Set(published).isSubset(of: plainTextAliases) else {
                throw Failure("Ordinary AI reading exported \(published).")
            }
        }
        for _ in 0..<4 { guard write() else { throw Failure("Could not re-copy the selection") } }
        var before = malloc_statistics_t(), after = malloc_statistics_t()
        malloc_zone_statistics(nil, &before)
        let start = DispatchTime.now().uptimeNanoseconds
        let iterations = 80
        for _ in 0..<iterations {
            guard autoreleasepool(invoking: write) else { throw Failure("Could not copy") }
        }
        let end = DispatchTime.now().uptimeNanoseconds
        malloc_zone_statistics(nil, &after)
        guard reader.selectedRange() == range, board.string(forType: .string) == value else {
            throw Failure("Copy moved the selection or changed its text")
        }
        if !recordBaseline {
            reader.setSelectedRange(NSRange(location: 0, length: 0))
            let count = board.changeCount
            guard !write(), board.changeCount == count else { throw Failure("Empty copy wrote to the pasteboard") }
        }
        let result: [String: Any] = ["types": published, "text": value, "iterations": iterations,
                                     "millisecondsPerCopy": Double(end - start) / 1e6 / Double(iterations),
                                     "netNativeMallocBytes": after.size_in_use - before.size_in_use, "visibleControls": 0]
        print(String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), as: UTF8.self))
    }

    private struct Failure: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    private static func need<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(message) }
        return value
    }
}
