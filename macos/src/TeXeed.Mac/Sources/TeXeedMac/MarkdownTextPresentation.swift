import AppKit

@MainActor struct MarkdownSourceViewport {
    let offset: Int
    let inset: CGFloat

    static func capture(in textView: NSTextView) -> MarkdownSourceViewport? {
        guard let scroll = textView.enclosingScrollView, let manager = textView.layoutManager,
              let container = textView.textContainer, let source = textView.textStorage, source.length > 0 else { return nil }
        let origin = textView.textContainerOrigin
        let y = scroll.contentView.documentVisibleRect.minY - origin.y
        guard y > 0 else { return nil }
        let glyph = manager.glyphIndex(for: NSPoint(x: 0, y: y), in: container)
        guard manager.isValidGlyphIndex(glyph) else { return nil }
        let character = manager.characterIndexForGlyph(at: glyph)
        let line = (source.string as NSString).lineRange(for: NSRange(location: character, length: 0))
        guard let row = firstFragment(of: line, in: manager) else { return nil }
        return MarkdownSourceViewport(offset: line.location, inset: max(0, y - row.minY))
    }

    func restore(in textView: NSTextView) {
        guard let scroll = textView.enclosingScrollView, let manager = textView.layoutManager,
              let source = textView.textStorage, offset < source.length else { return }
        let line = (source.string as NSString).lineRange(for: NSRange(location: offset, length: 0))
        guard let row = Self.firstFragment(of: line, in: manager) else { return }
        scroll.layoutSubtreeIfNeeded()
        let clip = scroll.contentView
        var bounds = clip.bounds
        bounds.origin.y = textView.textContainerOrigin.y + row.minY + inset
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scroll.reflectScrolledClipView(clip)
    }

    private static func firstFragment(of line: NSRange, in manager: NSLayoutManager) -> NSRect? {
        let glyphs = manager.glyphRange(forCharacterRange: line, actualCharacterRange: nil)
        let glyph = (glyphs.location..<NSMaxRange(glyphs)).first { !manager.propertyForGlyph(at: $0).contains(.null) }
            ?? glyphs.location
        guard manager.isValidGlyphIndex(glyph) else { return nil }
        return manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
    }
}

struct MarkdownEditorLayout: Decodable {
    struct Inline: Decodable, Equatable {
        enum Kind: String, Decodable { case hidden, bold, italic, underline, strike, code, link, math, image, marker, task, cellBreak }
        let start: Int
        let length: Int
        let kind: Kind
        let value: String?
        let revealStart: Int
        let revealLength: Int

        var range: NSRange { NSRange(location: start, length: length) }
        // Body ranges include the original line endings and container prefixes.
        func body(in source: NSString) -> NSRange? {
            guard revealStart >= 0, revealLength > 2, revealStart + revealLength <= source.length else { return nil }
            let end = revealStart + revealLength
            var width = 1
            switch kind {
            case .math:
                if source.character(at: revealStart) == 92 || source.character(at: revealStart + 1) == 36 { width = 2 }
            case .code:
                while revealStart + width < end && source.character(at: revealStart + width) == 96 { width += 1 }
            default: return nil
            }
            guard revealLength > 2 * width else { return nil }
            return NSRange(location: revealStart + width, length: revealLength - 2 * width)
        }

        var isReplacement: Bool {
            switch kind {
            case .hidden, .math, .image, .marker, .task, .cellBreak: true
            case .bold, .italic, .underline, .strike, .code, .link: false
            }
        }
    }

    struct Block: Decodable, Equatable {
        enum Kind: String, Decodable { case heading, quote, listItem, thematicBreak, table, code, math, image }
        let start: Int
        let length: Int
        let kind: Kind
        let level: Int
        let value: String?
        var equationTag: String? = nil

        var range: NSRange { NSRange(location: start, length: length) }
    }

    struct Table: Decodable {
        struct Cell: Decodable {
            let text: String
            let markdown: String
            let inlines: [Inline]
            var expandedText: String? = nil
            var editingText: String { expandedText ?? text }
        }

        let start: Int
        let source: String
        let columns: [String?]
        let rows: [[Cell]]
        var range: NSRange { NSRange(location: start, length: source.utf16.count) }
    }

    let blocks: [Block]
    let inlines: [Inline]
    let tables: [Table]?
    let imageAlternativeText: [Int: String]?
    var mathOperators: [Int: Int]? = nil

    func retainingTable(_ table: Table) -> MarkdownEditorLayout {
        let current = tables ?? []
        return MarkdownEditorLayout(blocks: blocks, inlines: inlines,
                                    tables: (current.filter { $0.start != table.start } + [table]).sorted { $0.start < $1.start },
                                    imageAlternativeText: imageAlternativeText)
    }

    func afterEdit(_ edited: NSRange, delta: Int) -> MarkdownEditorLayout {
        let previous = NSRange(location: edited.location, length: max(0, edited.length - delta))
        func adjust(_ range: NSRange, keepOverlaps: Bool) -> NSRange? {
            if NSMaxRange(range) <= previous.location { return range }
            if range.location >= NSMaxRange(previous) {
                return NSRange(location: range.location + delta, length: range.length)
            }
            if keepOverlaps, range.location < previous.location, NSMaxRange(range) > NSMaxRange(previous) {
                return NSRange(location: range.location, length: max(0, range.length + delta))
            }
            return nil
        }
        let adjustedInlines = inlines.compactMap { item -> Inline? in
            guard let range = adjust(item.range, keepOverlaps: !item.isReplacement || item.kind == .image) else { return nil }
            let reveal = item.revealStart < 0 ? nil : adjust(NSRange(location: item.revealStart, length: item.revealLength), keepOverlaps: true)
            return Inline(start: range.location, length: range.length, kind: item.kind, value: item.value,
                          revealStart: reveal?.location ?? -1, revealLength: reveal?.length ?? 0)
        }
        let adjustedBlocks = blocks.compactMap { item -> Block? in
            guard let range = adjust(item.range, keepOverlaps: item.kind != .table) else { return nil }
            return Block(start: range.location, length: range.length, kind: item.kind, level: item.level, value: item.value, equationTag: item.equationTag)
        }
        let adjustedTables = tables?.compactMap { table -> Table? in
            guard let range = adjust(table.range, keepOverlaps: false) else { return nil }
            return Table(start: range.location, source: table.source, columns: table.columns, rows: table.rows)
        }
        let adjustedAlternatives = imageAlternativeText.map { alternatives in
            var adjusted: [Int: String] = [:]
            for (start, alternative) in alternatives {
                if let range = adjust(NSRange(location: start, length: 1), keepOverlaps: false) {
                    adjusted[range.location] = alternative
                }
            }
            return adjusted
        }
        return MarkdownEditorLayout(blocks: adjustedBlocks, inlines: adjustedInlines, tables: adjustedTables,
                                    imageAlternativeText: adjustedAlternatives)
    }
}

@MainActor final class MarkdownTextPresentation: NSObject, @preconcurrency NSLayoutManagerDelegate {
    private struct Decoration {
        let range: NSRange
        let reveal: NSRange?
        let object: Object?
        var formulaIndex: Int? = nil
        var displayFormula = false
    }

    private struct Object {
        enum Content { case label(NSAttributedString), image(NSImage), imageCaption(NSAttributedString), table(MarkdownNativeTable), rule }
        let content: Content
        let bounds: NSRect
        var overflow: EquationScroll? = nil
        var animation: MarkdownGIF? = nil
    }

    private let textView: NSTextView
    private let manager: NSLayoutManager
    private let storage: NSTextStorage
    private let container: NSTextContainer
    private(set) var sourcePath: String
    private(set) var drafts = MarkdownFenceDrafts()
    let code: MarkdownCodeLayout
    private var sourceFont: NSFont
    private var codeCharacters = IndexSet()
    private var codePrefixes = IndexSet()
    private(set) var quotedRows = [Int: MarkdownListedQuote]()
    private var quoteStyles = [CGFloat: NSParagraphStyle]()
    private(set) var atomicBlocks = [MarkdownEditorLayout.Block]()
    private var layout: MarkdownEditorLayout? {
        didSet {
            codeCharacters.removeAll()
            pictureIndents.removeAll(keepingCapacity: true)
            if let layout {
                // The bridge returns both sequences in source order. Walk container
                // boundaries only when a picture needs a continuation indent.
                var cursor = 0
                var ends = [Int]()
                for item in layout.inlines where item.kind == .image {
                    ends.removeAll { $0 <= item.start }
                    while cursor < layout.blocks.count && layout.blocks[cursor].start <= item.start {
                        let block = layout.blocks[cursor]
                        if (block.kind == .listItem || block.kind == .quote) && NSMaxRange(block.range) > item.start {
                            ends.append(NSMaxRange(block.range))
                        }
                        cursor += 1
                    }
                    if !ends.isEmpty { pictureIndents[item.start] = CGFloat(ends.count) * 36 }
                }
            }
            atomicBlocks = (layout?.blocks ?? []).filter {
                $0.kind == .code || $0.kind == .math || $0.kind == .table || $0.kind == .image
            }.sorted { $0.start < $1.start }
            quotedRows = MarkdownListedQuote.rows(layout?.blocks ?? [], source: storage.mutableString)
            if !quotedRows.isEmpty {
                for block in atomicBlocks {
                    var position = block.start
                    while position < min(storage.length, NSMaxRange(block.range)) {
                        let line = storage.mutableString.lineRange(for: NSRange(location: position, length: 0))
                        quotedRows.removeValue(forKey: line.location)
                        position = NSMaxRange(line)
                    }
                }
                for start in pictureIndents.keys {
                    let line = storage.mutableString.lineRange(for: NSRange(location: start, length: 0))
                    if let quote = quotedRows[line.location] { pictureIndents[start] = quote.indent }
                }
            }
            code.update(atomicBlocks, source: storage.mutableString, font: sourceFont, dark: dark)
            for block in atomicBlocks where block.kind == .code {
                codeCharacters.insert(integersIn: block.start..<NSMaxRange(block.range))
            }
        }
    }
    private var parseTask: Task<Void, Never>?
    private var layoutRequest = 0
    private var pasteCaret: Int?

    func revealAfterPaste(_ offset: Int) { pasteCaret = offset }
    func cancelPasteReveal() { pasteCaret = nil }

    // Only the final layout knows where the second picture wrapped. Consume
    // this request once and leave a later wheel gesture or selection alone.
    private func finishPasteReveal() {
        guard let offset = pasteCaret else { return }
        pasteCaret = nil
        guard textView.window?.firstResponder === textView,
              textView.selectedRange() == NSRange(location: offset, length: 0),
              let scroll = textView.enclosingScrollView, storage.length > 0, offset <= storage.length else { return }
        let glyph = manager.glyphIndexForCharacter(at: min(offset, storage.length - 1))
        guard manager.isValidGlyphIndex(glyph) else { return }
        let line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            .offsetBy(dx: textView.textContainerOrigin.x, dy: textView.textContainerOrigin.y)
        let visible = textView.visibleRect
        guard line.maxY > visible.maxY || line.minY < visible.minY else { return }
        scroll.layoutSubtreeIfNeeded()
        let clip = scroll.contentView
        var bounds = clip.bounds
        bounds.origin.y = line.maxY > visible.maxY ? line.maxY - visible.height + 6 : line.minY - 6
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scroll.reflectScrolledClipView(clip)
    }
    private let math: AIReadingMath
    private final class PictureAsset {
        let image: NSImage
        let animation: MarkdownGIF?
        @MainActor init?(_ url: URL) {
            animation = url.pathExtension.lowercased() == "gif" ? MarkdownGIF(url: url) : nil
            guard let image = animation?.image ?? AIReadingPictures.localImage(url),
                  image.size.width > 0, image.size.height > 0 else { return nil }
            self.image = image
        }
    }
    private let images = NSCache<NSString, PictureAsset>()
    private var decorations: [Decoration] = []
    let pictures = MarkdownPictureNavigation()
    // The last source line reserves space below its baseline for a single
    // preview. No attachment character is added to the editable text.
    private struct SourcePreview {
        let end: Int
        let selection: NSRange
        let indent: CGFloat
        let width: CGFloat
        let object: Object
    }
    private var sourcePreview: SourcePreview?
    // A formula can have multiple visual fragments. Always move within its
    // single UTF-16 source range, even when the first piece is off screen.
    func formulaDestination(at offset: Int, back: Bool, word: Bool, extending: Bool) -> Int? {
        guard let layout = verifiedLayout else { return nil }
        let hit = back ? offset - 1 : offset
        // Inline spans arrive sorted by source offset. Math bodies contain
        // no nested Markdown spans, but emphasis can start at the same point.
        let items = layout.inlines
        var low = 0, high = items.count
        while low < high {
            let mid = low + (high - low) / 2
            if items[mid].start <= hit { low = mid + 1 } else { high = mid }
        }
        guard low > 0 else { return nil }
        let start = items[low - 1].start
        while low > 0 && items[low - 1].start == start {
            low -= 1
            if items[low].kind == .math { break }
        }
        let item = items[low]
        guard item.kind == .math, NSLocationInRange(hit, item.range) else { return nil }
        let source = storage.mutableString
        let end = NSMaxRange(item.range)
        guard end <= source.length, let body = item.body(in: source) else { return nil }
        if !word {
            let unit = source.rangeOfComposedCharacterSequence(at: back ? offset - 1 : offset)
            return back ? unit.location : NSMaxRange(unit)
        }
        if !extending {
            if back { return item.start }
            if source.character(at: item.start) == 92 { return end }
            if offset < body.location { return body.location }
            let column = offset - body.location
            if let value = item.value, value.utf8.contains(where: { $0 == 32 || $0 == 9 || $0 == 10 || $0 == 13 }) ||
                (value.utf16.count / 2 > column + 1 && (layout.mathOperators?[item.start] ?? 0) > column + 1) {
                return end
            }
        }
        // Source navigation groups consecutive symbols separately from TeX
        // command names. Extension never selects a whole preview implicitly.
        func category(_ index: Int) -> Int {
            let c = source.character(at: index)
            if c == 32 || c == 9 || c == 10 || c == 13 { return 0 }
            if let scalar = Unicode.Scalar(c), CharacterSet.alphanumerics.contains(scalar) || c == 95 { return 1 }
            return 2
        }
        var next = offset
        if back {
            while next > item.start && category(next - 1) == 0 { next -= 1 }
            if next == item.start { return next }
            let group = category(next - 1)
            while next > item.start && category(next - 1) == group {
                next = source.rangeOfComposedCharacterSequence(at: next - 1).location
            }
        } else {
            let group = category(next)
            while next < end && category(next) == group {
                next = NSMaxRange(source.rangeOfComposedCharacterSequence(at: next))
            }
            while next < end && category(next) == 0 { next += 1 }
        }
        return next
    }

    // Hidden opening markers belong to the word on their right, closing
    // markers to the word on their left. Cross only one kind at a time.
    func inlineClickTarget(_ offset: Int) -> Int? {
        guard !needsLayout, offset >= 0, offset <= storage.length else { return nil }
        let opening = offset > 0 && hidden.contains(offset - 1)
        guard opening || hidden.contains(offset) else { return nil }
        var low = 0, high = decorations.count
        while low < high {
            let mid = low + (high - low) / 2
            if decorations[mid].range.location < offset { low = mid + 1 } else { high = mid }
        }
        var index = opening ? low - 1 : low
        var target = offset
        while decorations.indices.contains(index) {
            let item = decorations[index]
            guard item.object == nil, let reveal = item.reveal, !revealed.contains(index) else { break }
            let range = item.range
            if opening {
                guard NSMaxRange(range) == target, range.location == reveal.location else { break }
                target = range.location
                index -= 1
            } else {
                guard range.location == target, NSMaxRange(range) == NSMaxRange(reveal) else { break }
                target = NSMaxRange(range)
                index += 1
            }
        }
        guard target != offset else { return nil }
        let marker = storage.mutableString.character(at: opening ? target : offset)
        // Heading and container prefixes remain outside the paragraph body.
        switch marker {
        case 42, 95, 126, 96, 91, 93, 60: return target // * _ ~ ` [ ] <
        default: return nil
        }
    }

    func refreshPictureEdge() { applyReveal() }
    private var tableViews: [Int: MarkdownNativeTable] = [:]
    private var unverifiedTables: Set<Int> = []
    private var needsLayout = true
    private var unchangedPrefix = 0
    private var placing: Task<Void, Never>?
    private var editingTable: MarkdownEditorLayout.Table?
    private var cellEditing: MarkdownCellEditing = .unavailable
    private var applyingTableHistory = false
    private let tableEdits = MarkdownTableEditQueue()
    private var lastWidth: CGFloat = 0
    private var dark = false
    var pendingLink: (() -> Void)?
    var followLocalLink: ((String) -> Void)?
    var revealEquationLine: ((Int) -> Void)?
    var captureTableSelection: (() -> MarkdownTableSelection?)?
    var applyRawTablePatch: ((Int, String, NSRange, String, MarkdownTableSelection?) -> Bool)?
    var returnToDocument: ((Int, Bool) -> Void)?
    var onTableContextMenu: ((NSPoint) -> NSMenu?)?
    var onError: ((String) -> Void)?
    private var hidden = IndexSet()
    // Keep the original source offsets for edge clicks and selection. Only
    // the first glyph of a collapsed backtick run occupies horizontal space.
    private var codePadding = IndexSet()
    static let codeInset: CGFloat = 4.25

    func codeEdges(_ range: NSRange) -> (left: Bool, right: Bool) {
        let end = NSMaxRange(range)
        guard range.location < storage.length, end <= storage.length else { return (false, false) }
        let source = storage.mutableString
        return (range.location > 0 && source.character(at: range.location - 1) == 96,
                end < source.length && source.character(at: end) == 96)
    }

    private var objects: [Int: Object] = [:]
    private var revealed: IndexSet = []
    private var caret = -1
    private var color = NSColor.textColor
    private var readingPointSize: CGFloat

    init(textView: NSTextView, manager: NSLayoutManager, storage: NSTextStorage, container: NSTextContainer,
         path: String, sourceFont: NSFont, math: AIReadingMath) {
        self.textView = textView
        self.manager = manager
        self.storage = storage
        self.container = container
        self.sourcePath = path
        self.sourceFont = sourceFont
        code = MarkdownCodeLayout(textView, manager: manager, container: container, font: sourceFont)
        readingPointSize = Self.readingPointSize(forSourceSize: sourceFont.pointSize)
        self.math = math
        super.init()
        tableEdits.onHistory = { [weak self] redo in await self?.applyTableHistory(redo: redo) }
        manager.delegate = self
        math.onReady = { [weak self] _ in self?.refreshKeepingViewport() }
    }

    var readingFont: NSFont { .systemFont(ofSize: readingPointSize) }

    private static func readingPointSize(forSourceSize size: CGFloat) -> CGFloat { max(12, size + 1) }

    var inputBlocks: [MarkdownEditorLayout.Block] { layout?.blocks ?? [] }
    var inputInlines: [MarkdownEditorLayout.Inline] { layout?.inlines ?? [] }
    var codeEditor: MarkdownCellEditor? {
        if case let .native(editor) = cellEditing { return editor }
        return nil
    }
    var verifiedLayout: MarkdownEditorLayout? { needsLayout ? nil : layout }

    // A verified layout already has the matching cell editor. Restore both
    // before the first draw after returning from an unmodified source view.
    typealias Snapshot = (layout: MarkdownEditorLayout, editing: MarkdownCellEditing)
    var snapshot: Snapshot? { verifiedLayout.map { ($0, cellEditing) } }

    func start(color: NSColor, dark: Bool, previous: Snapshot?) {
        self.color = color
        self.dark = dark
        if previous != nil { trackFootnotes(storage.mutableString.range(of: "[^", options: .literal).location != NSNotFound) }
        layout = previous?.layout
        cellEditing = previous?.editing ?? .unavailable
        needsLayout = previous == nil
        applyTypography()
        updateCaret()
        if needsLayout {
            requestLayout(delay: false)
        } else {
            refreshDecorations()
        }
    }

    func stop() {
        trackFootnotes(false)
        pendingLink = nil
        parseTask?.cancel()
        placing?.cancel()
        tableEdits.cancelAll()
        math.onReady = nil
        for table in tableViews.values {
            table.retire()
            table.removeFromSuperview()
        }
        tableViews.removeAll(keepingCapacity: true)
        (container as? MarkdownTextContainer)?.codeFrames = []
        manager.delegate = nil
        if storage.length > 0 {
            let range = NSRange(location: 0, length: storage.length)
            storage.removeAttribute(.strikethroughStyle, range: range)
            storage.removeAttribute(.underlineStyle, range: range)
            storage.removeAttribute(.backgroundColor, range: range)
            storage.removeAttribute(.paragraphStyle, range: range)
            invalidate(range)
        }
    }

    func updatePath(_ path: String) {
        sourcePath = path
        refreshDecorations()
    }

    func updateColor(_ color: NSColor, dark: Bool, sourceFont: NSFont) {
        self.sourceFont = sourceFont
        code.update(atomicBlocks, source: storage.mutableString, font: sourceFont, dark: dark)
        self.color = color
        self.dark = dark
        applyTypography()
        refreshDecorations()
    }

    func updateSourceFont(_ font: NSFont) {
        guard font != sourceFont else { return }
        sourceFont = font
        code.update(atomicBlocks, source: storage.mutableString, font: font, dark: dark)
        let updated = Self.readingPointSize(forSourceSize: font.pointSize)
        readingPointSize = updated
        applyTypography()
        refreshDecorations()
    }

    func textChanged(in range: NSRange, delta: Int) {
        closeFootnote()
        pendingLink = nil
        if let pending = pasteCaret {
            pasteCaret = range.location == pending && range.length == delta ? NSMaxRange(range) : nil
        }
        drafts.changed(in: storage.mutableString, range: range, delta: delta, blocks: atomicBlocks)
        code.edited(range, delta: delta)
        // Keep only complete lines preceding every edit since the last parse.
        // A removed multiline item may have styled text before the edited line.
        let line = storage.mutableString.lineRange(for: NSRange(location: max(0, range.location - 1), length: 0))
        unchangedPrefix = needsLayout ? min(unchangedPrefix, line.location) : line.location
        let limit = unchangedPrefix
        if let layout, limit > 0,
           layout.blocks.contains(where: { $0.start < limit && NSMaxRange($0.range) > limit }) ||
           layout.inlines.contains(where: { $0.start < limit && NSMaxRange($0.range) > limit }) {
            unchangedPrefix = 0
        }
        needsLayout = true
        let previouslyEdited = NSRange(location: range.location, length: max(0, range.length - delta))
        let previous = layout?.tables
        // Undo in one cell can change a different table in the same document.
        let changedTable = editingTable ?? (applyingTableHistory ? previous?.first {
            previouslyEdited.location >= $0.start && NSMaxRange(previouslyEdited) <= NSMaxRange($0.range)
        } : nil)
        let retained = changedTable.flatMap { table in
            previouslyEdited.location >= table.start && NSMaxRange(previouslyEdited) <= NSMaxRange(table.range) ? table : nil
        }
        layout = layout?.afterEdit(range, delta: delta)
        if delta != 0, let previous {
            let moving = previous.compactMap { table -> (Int, MarkdownNativeTable, Bool)? in
                guard table.start != retained?.start, table.start >= NSMaxRange(previouslyEdited),
                      let view = tableViews.removeValue(forKey: table.start) else { return nil }
                return (table.start + delta, view, unverifiedTables.remove(table.start) != nil)
            }
            for (start, view, provisional) in moving {
                tableViews[start] = view
                if provisional { unverifiedTables.insert(start) }
            }
        }
        if let retainedBoundaryTable {
            unverifiedTables.remove(retainedBoundaryTable.start)
            layout = layout?.retainingTable(retainedBoundaryTable)
        } else if let retained {
            let updated = NSRange(location: retained.start, length: retained.range.length + delta)
            if NSMaxRange(updated) <= storage.length, updated.length > 0 {
                let raw = (storage.string as NSString).substring(with: updated)
                let next: MarkdownEditorLayout.Table
                if applyingTableHistory, case let .native(editor) = cellEditing, let verified = editor.restructure(raw) {
                    next = verified.table(at: retained.start)
                    unverifiedTables.remove(retained.start)
                } else {
                    next = .init(start: retained.start, source: raw, columns: retained.columns, rows: retained.rows)
                    unverifiedTables.insert(retained.start)
                }
                layout = layout?.retainingTable(next)
            }
        }
        // Attributes are updated after NSTextStorage finishes its editing pass.
        requestLayout(delay: !applyingTableHistory)
    }

    func updateAfterEdit(in range: NSRange) {
        applyTypography(in: range)
        refreshDecorations(reusing: unchangedPrefix)
    }

    func compositionEnded() {
        if needsLayout { requestLayout(delay: false) }
    }

    private func requestLayout(delay: Bool) {
        parseTask?.cancel()
        layoutRequest += 1
        let source = storage.string
        let drafts = drafts
        let editor = MarkdownCellEditing.load
        parseTask = Task { [weak self] in
            do {
                if delay { try await Task.sleep(for: .milliseconds(110)) }
                var request = BridgeRequest("markdownLayout")
                request.text = drafts.parserText(source)
                let value: MarkdownEditorLayout = try await Bridge.required(request)
                let editing = await editor.value
                guard let self, !Task.isCancelled, !textView.hasMarkedText(), self.storage.string.utf16.elementsEqual(source.utf16) else { return }
                cellEditing = editing
                let anchor = MarkdownSourceViewport.capture(in: textView)
                // Definitions and fences can change formatting upstream. Reuse a
                // prefix only when the parser confirms all of its style spans.
                var suffix: NSRange?
                let limit = unchangedPrefix
                if let layout, limit > 0, limit <= storage.length,
                   layout.blocks.lazy.filter({ $0.start < limit }).elementsEqual(value.blocks.lazy.filter { $0.start < limit }),
                   layout.inlines.lazy.filter({ $0.start < limit }).elementsEqual(value.inlines.lazy.filter { $0.start < limit }) {
                    suffix = NSRange(location: limit, length: storage.length - limit)
                }
                trackFootnotes((source as NSString).range(of: "[^", options: .literal).location != NSNotFound)
                layout = value
                needsLayout = false
                unverifiedTables.removeAll(keepingCapacity: true)
                applyTypography(in: suffix)
                refreshDecorations(reusing: suffix?.location ?? 0)
                unchangedPrefix = 0
                anchor?.restore(in: textView)
                finishPasteReveal()
                let jump = pendingLink
                pendingLink = nil
                jump?()
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled { self?.onError?("Markdown 排版失败：\(error.localizedDescription)") }
            }
        }
    }

    func updateCaret() {
        let next = textView.window?.firstResponder === textView ? textView.selectedRange().location : -1
        guard next != caret else {
            if !revealed.isEmpty { refreshTip() }
            return
        }
        closeFootnote()
        caret = next
        applyReveal()
        refreshTip()
        if textView.selectedRange().length == 0 { code.reveal(next) }
    }

    func viewportChanged() {
        closeFootnote()
        if tip != nil { textView.needsDisplay = true }
        if abs(viewportWidth - lastWidth) >= 0.5 { refreshDecorations() }
        schedulePlacement()
    }

    var applyBoundaryEdit: ((NSRange, String, NSRange) -> Bool)?
    var restoreBodySelection: ((Int, Int) -> Void)?
    private var retainedBoundaryTable: MarkdownEditorLayout.Table?

    func replaceBoundary(_ range: NSRange, expected: NSString, replacement: String, caret: Int,
                         table: MarkdownEditorLayout.Table?) -> Bool {
        guard NSMaxRange(range) <= storage.length, storage.length == expected.length,
              storage.mutableString.substring(with: range).utf16.elementsEqual(expected.substring(with: range).utf16) else { return false }
        retainedBoundaryTable = table
        defer { retainedBoundaryTable = nil }
        return applyBoundaryEdit?(range, replacement, NSRange(location: caret, length: 0)) == true
    }

    var canInsertTable: Bool {
        let selection = textView.selectedRange()
        return textView.isEditable && !editingCell && !textView.hasMarkedText() && textView.selectedRanges.count == 1 &&
            selection.length == 0 && selection.location <= storage.length &&
            !atomicBlocks.contains { selection.location >= $0.start && selection.location <= NSMaxRange($0.range) }
    }

    func chooseTableSize() {
        guard canInsertTable, let window = textView.window, case let .native(parser) = MarkdownCellEditing.shared else { return }
        let request = layoutRequest
        let selection = textView.selectedRange()
        MarkdownTableSize.choose(in: window) { [weak self] size in
            guard let self, let size, self.textView.window != nil, !self.textView.isHiddenOrHasHiddenAncestor,
                  self.layoutRequest == request, self.canInsertTable, self.textView.selectedRange() == selection else { return }
            self.insertTable(at: selection.location, rows: size.rows, columns: size.columns, parser: parser)
        }
    }

    private func insertTable(at offset: Int, rows: Int, columns: Int, parser: MarkdownCellEditor) {
        guard let snapshot = parser.restructure(storage.string, action: .insert, row: offset, target: rows, width: columns),
              let leading = snapshot.leading, let trailing = snapshot.trailing, let start = snapshot.replaceStart,
              start >= 0, start <= offset else {
            onError?("当前位置无法插入表格，请在正文或空行中重试。")
            return
        }
        let first = start + leading.utf16.count
        let model = snapshot.table(at: first)
        if layout == nil { layout = MarkdownEditorLayout(blocks: [], inlines: [], tables: [], imageAlternativeText: nil) }
        cellEditing = .native(parser)
        guard replaceBoundary(NSRange(location: start, length: offset - start), expected: storage.mutableString,
                              replacement: leading + snapshot.source + trailing, caret: first, table: model) else { return }
        textView.scrollRangeToVisible(NSRange(location: first, length: 1))
        placeTables()
        tableViews[first]?.focusFirstCell(header: true)
    }

    func completeTableHeader(at selection: NSRange, newline: String) -> Bool {
        let source = storage.mutableString
        let end = selection.location
        guard selection.length == 0, end >= 3, end <= source.length, source.character(at: end - 1) == 124,
              end == source.length || [10, 13].contains(source.character(at: end)),
              case let .native(parser) = MarkdownCellEditing.shared else { return false }
        let first = source.lineRange(for: NSRange(location: end - 1, length: 0)).location
        guard let completed = parser.restructure(storage.string, action: .completeHeader, row: first, column: end,
                                                 target: newline.utf16.count) else { return false }
        let model = completed.table(at: first)
        let range = NSRange(location: first, length: end - first)
        // Install the parsed cells in the same keystroke so fast input does
        // not land in the divider while the document parse is pending.
        if layout == nil { layout = MarkdownEditorLayout(blocks: [], inlines: [], tables: [], imageAlternativeText: nil) }
        cellEditing = .native(parser)
        guard replaceBoundary(range, expected: source, replacement: completed.source, caret: first, table: model) else { return false }
        textView.scrollRangeToVisible(NSRange(location: first, length: 1))
        placeTables()
        tableViews[first]?.focusFirstCell(header: false)
        return true
    }

    func enterTable(key: UInt16, selecting: Bool, anchor: Int, offset: Int) -> Bool {
        guard !tableViews.isEmpty, let tables = layout?.tables else { return false }
        let back = key == 123 || key == 126
        let vertical = key >= 125
        let text = storage.mutableString
        if !vertical {
            let index = back ? offset - 1 : offset
            guard index >= 0, index < text.length,
                  (back ? [9, 10, 13, 32, 62] : [10, 13]).contains(text.character(at: index)) else { return false }
        }
        let line = text.lineRange(for: NSRange(location: offset, length: 0))
        var end = NSMaxRange(line)
        while end > line.location && [10, 13].contains(text.character(at: end - 1)) { end -= 1 }
        if !vertical && offset != (back ? line.location : end) {
            guard back, offset == line.location + MarkdownTableProse.prefix(text, line: line).utf16.count else { return false }
        }
        let cursor = MarkdownTableProse.neighbor(text, boundary: back ? line.location : end, before: back)
        guard let model = tables.first(where: { back ? NSMaxRange($0.range) == cursor : $0.start == cursor }),
              let table = tableViews[model.start] else { return false }
        var x: CGFloat?
        if vertical {
            let point = textView.firstRect(forCharacterRange: NSRange(location: offset, length: 0), actualRange: nil)
            let edge = textView.firstRect(forCharacterRange: NSRange(location: back ? line.location : end, length: 0), actualRange: nil)
            guard abs(point.midY - edge.midY) < 1, let window = textView.window else { return false }
            x = window.convertPoint(fromScreen: point.origin).x
        }
        if table.superview == nil {
            textView.scrollRangeToVisible(NSRange(location: model.start, length: 0))
            placeTables()
        }
        return table.enterFromBody(before: !back, anchor: selecting ? anchor : nil, entry: offset, x: x)
    }

    func dragIntoTable(anchor: Int, point: NSPoint) -> Bool {
        guard !tableViews.isEmpty else { return false }
        let hit = textView.characterIndexForInsertion(at: point)
        for model in layout?.tables ?? [] {
            guard let table = tableViews[model.start], table.superview === textView else { continue }
            let before = anchor < model.start
            guard before || anchor >= NSMaxRange(model.range) else { continue }
            guard table.frame.contains(point) || (before ? hit >= NSMaxRange(model.range) : hit < model.start) else { continue }
            return table.dragFromBody(before: before, anchor: anchor, point: point)
        }
        return false
    }

    var editingCell: Bool { tableViews.values.contains(where: \.isEditing) }
    var pendingTableEdit: Bool { tableEdits.hasPendingEdit }
    var pendingTableRedoAvailability: Bool? { tableEdits.redoAvailability }

    func flushTableEdits() async { await tableEdits.flush() }

    func performHistory(redo: Bool, fromCell: Bool = false) -> Bool {
        if case .native = cellEditing {
            applyDocumentHistory(redo: redo)
            return true
        }
        guard fromCell || tableEdits.hasPendingEdit else { return false }
        tableEdits.enqueueHistory(redo: redo)
        return true
    }

    private func applyDocumentHistory(redo: Bool) {
        applyingTableHistory = true
        defer { applyingTableHistory = false }
        if redo { textView.undoManager?.redo() }
        else { textView.undoManager?.undo() }
    }

    private func applyTableHistory(redo: Bool) async {
        let before = storage.string
        applyDocumentHistory(redo: redo)
        guard !before.utf16.elementsEqual(storage.string.utf16) else { return }
        while needsLayout, !Task.isCancelled, let parseTask {
            let request = layoutRequest
            await parseTask.value
            if layoutRequest == request { return }
        }
    }

    private var pictureIndents = [Int: CGFloat]()
    private var pictureStyles = [CGFloat: NSParagraphStyle]()
    private var codeTabStyle: NSParagraphStyle?

    private func applyTypography(in requested: NSRange? = nil) {
        let all = NSRange(location: 0, length: storage.length)
        let extent = requested.map { NSIntersectionRange($0, all) } ?? all
        guard extent.length > 0 else { return }
        let source = storage.string as NSString
        let textFont = readingFont
        let fonts = NSFontManager.shared
        storage.beginEditing()
        storage.addAttributes([.font: textFont, .foregroundColor: color], range: extent)
        storage.removeAttribute(.strikethroughStyle, range: extent)
        storage.removeAttribute(.underlineStyle, range: extent)
        storage.removeAttribute(.backgroundColor, range: extent)
        code.resetColors(in: extent)
        // Removing the paragraph attribute from ordinary text makes AppKit repair the
        // whole paragraph during typing, obscuring the character range of a new fence.
        if codeTabStyle != nil || !pictureStyles.isEmpty || !quoteStyles.isEmpty {
            storage.enumerateAttribute(.paragraphStyle, in: extent) { value, range, _ in
                if let style = value as? NSParagraphStyle, style == codeTabStyle || style == pictureStyles[style.headIndent] || style == quoteStyles[style.headIndent] {
                    storage.addAttribute(.paragraphStyle, value: NSParagraphStyle.default, range: range)
                }
            }
        }
        manager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: extent)
        if let layout {
            let palette = Palette(dark: dark)
            let codeBackground = palette.panel
            let linkStyle: [NSAttributedString.Key: Any] = [.foregroundColor: palette.accent,
                .underlineStyle: NSUnderlineStyle.single.rawValue]
            let headingFactors: [CGFloat] = [1, 1.85, 1.48, 1.23, 1.10, 1, 1]
            for block in layout.blocks where NSMaxRange(block.range) <= all.length {
                if block.kind == .heading, headingFactors.indices.contains(block.level) {
                    let range = NSIntersectionRange(source.lineRange(for: block.range), extent)
                    guard range.length > 0 else { continue }
                    storage.addAttribute(.font, value: NSFont.systemFont(ofSize: textFont.pointSize * headingFactors[block.level], weight: .semibold), range: range)
                } else if block.kind == .code {
                    let range = NSIntersectionRange(block.range, extent)
                    if range.length > 0 {
                        storage.addAttribute(.font, value: sourceFont, range: range)
                        if source.range(of: "\t", options: .literal, range: range).location != NSNotFound {
                            let style = NSMutableParagraphStyle()
                            style.tabStops = []
                            style.defaultTabInterval = ("    " as NSString).size(withAttributes: [.font: sourceFont]).width
                            codeTabStyle = style
                            storage.addAttribute(.paragraphStyle, value: style, range: range)
                        }
                    }
                }
            }
            for (position, indent) in pictureIndents where NSLocationInRange(position, extent) {
                let range = source.lineRange(for: NSRange(location: position, length: 0))
                if pictureStyles[indent] == nil {
                    let style = NSMutableParagraphStyle()
                    style.headIndent = indent
                    pictureStyles[indent] = style
                }
                if let style = pictureStyles[indent] { storage.addAttribute(.paragraphStyle, value: style, range: range) }
            }
            for quote in quotedRows.values where NSLocationInRange(quote.start, extent) {
                let line = source.lineRange(for: NSRange(location: quote.start, length: 0))
                if quoteStyles[quote.indent] == nil {
                    let style = NSMutableParagraphStyle()
                    style.firstLineHeadIndent = quote.indent
                    style.headIndent = quote.indent
                    quoteStyles[quote.indent] = style
                }
                if let style = quoteStyles[quote.indent] { storage.addAttribute(.paragraphStyle, value: style, range: line) }
            }
            for item in layout.inlines where !item.isReplacement && NSMaxRange(item.range) <= all.length {
                let range = NSIntersectionRange(item.range, extent)
                guard range.length > 0 else { continue }
                switch item.kind {
                case .bold, .italic:
                    storage.enumerateAttribute(.font, in: range) { value, run, _ in
                        let font = value as? NSFont ?? textFont
                        storage.addAttribute(.font, value: fonts.convert(font, toHaveTrait: item.kind == .bold ? .boldFontMask : .italicFontMask), range: run)
                    }
                case .underline:
                    storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
                case .strike:
                    storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
                case .code:
                    storage.addAttribute(.font, value: NSFont.monospacedSystemFont(ofSize: textFont.pointSize, weight: .regular), range: range)
                    storage.addAttribute(.backgroundColor, value: codeBackground, range: range)
                case .link:
                    storage.addAttributes(linkStyle, range: range)
                default: break
                }
            }
        }
        AIReadingEmoji.styleEditor(storage, in: extent)
        storage.endEditing()
    }

    private func refreshDecorations(reusing prefix: Int = 0) {
        let source = storage.string as NSString
        let old = decorations
        guard let layout else { return }
        var next: [Decoration] = []
        var photos = [MarkdownPicture]()
        var specs: [AIMathSpec] = []
        let width = viewportWidth
        lastWidth = width
        let rich = layout.blocks.compactMap { block -> (block: MarkdownEditorLayout.Block, range: NSRange)? in
            if block.kind == .math, NSMaxRange(block.range) <= source.length { return (block, block.range) }
            guard [.image, .thematicBreak].contains(block.kind),
                  let range = completeLineRange(for: block.range, in: source) else { return nil }
            return (block, range)
        }
        // Keep the path as ordinary selectable source. The closing delimiter
        // carries the warning without inserting any text into the document.
        func unreadable(_ range: NSRange) {
            var end = NSMaxRange(range)
            while end > range.location && (source.character(at: end - 1) == 32 || source.character(at: end - 1) == 9) { end -= 1 }
            guard end > range.location else { return }
            let last = NSRange(location: end - 1, length: 1)
            let marker = source.substring(with: last)
            guard marker == ")" || marker == "]" else { return }
            let text = NSMutableAttributedString(string: marker, attributes: [.font: readingFont, .foregroundColor: color])
            text.append(NSAttributedString(string: "  无法读取", attributes: [
                .font: NSFont.systemFont(ofSize: readingFont.pointSize * 0.85), .foregroundColor: color.withAlphaComponent(0.75)]))
            let size = text.size()
            let bounds = NSRect(x: 0, y: readingFont.descender, width: ceil(size.width), height: ceil(size.height))
            next.append(Decoration(range: last, reveal: nil, object: Object(content: .imageCaption(text), bounds: bounds)))
        }
        richMargins.removeAll(keepingCapacity: true)
        for (block, range) in rich {
            var margin = BlockMargin()
            if block.kind != .thematicBreak && (block.level > 0 || [9, 32, 62].contains(source.character(at: block.start))) {
                margin = blockMargin(block, width: width)
            }
            let available = width - margin.inset
            let object: Object?
            switch block.kind {
            case .math:
                let spec = AIMathSpec(source: block.value ?? "", display: true)
                guard !spec.source.isEmpty else { continue }
                specs.append(spec)
                object = displayFormula(spec, tag: block.equationTag, width: available)
            case .image:
                object = image(block.value, alternative: layout.imageAlternativeText?[block.start], width: available)
                if object == nil { unreadable(block.range) }
            case .thematicBreak: object = Object(content: .rule, bounds: NSRect(x: 0, y: -3, width: width, height: 13))
            default: object = nil
            }
            if let object {
                if margin.inset > 0 { richMargins[range.location] = margin }
                if block.kind == .image, case .image = object.content,
                   let photo = MarkdownPicture(range, in: source, standalone: true, indent: margin.inset) { photos.append(photo) }
                next.append(Decoration(range: range, reveal: range, object: object, displayFormula: block.kind == .math))
            }
        }
        var prefixes = IndexSet()
        // The table owns the entire physical block. Do not also install
        // replacement glyphs for its quote bars or list marker.
        // Keep noneditable prefixes out of the per-caret reveal list.
        codePrefixes.removeAll()
        for frame in code.frames where !frame.continuation.isEmpty {
            let depth = layout.blocks.filter { $0.kind == .listItem && $0.start <= frame.codeStart(0) &&
                NSMaxRange($0.range) > frame.codeStart(0) }.count
            let block = MarkdownEditorLayout.Block(start: frame.range.location, length: frame.range.length,
                                                     kind: .code, level: depth, value: nil)
            let margin = blockMargin(block, width: width)
            frame.margin = margin
            frame.inset = min(margin.inset, max(0, width - frame.gutter - 40))
            for i in 0..<frame.count {
                let cut = frame.prefix(i)
                if cut.length == 0 { continue }
                codePrefixes.insert(integersIn: cut.location..<NSMaxRange(cut))
            }
        }
        prefixes.formUnion(codePrefixes)
        for table in layout.tables ?? [] {
            prefixes.insert(integersIn: table.start..<NSMaxRange(table.range))
        }
        for quote in quotedRows.values where !quote.prefix.isEmpty && !prefixes.contains(quote.start) {
            prefixes.insert(integersIn: quote.start..<NSMaxRange(quote.range))
            next.append(Decoration(range: quote.range, reveal: nil, object: nil))
        }
        var coveredUntil = 0
        for (position, item) in layout.inlines.enumerated() where item.start >= coveredUntil && item.isReplacement && NSMaxRange(item.range) <= source.length &&
            !rich.contains(where: { NSIntersectionRange($0.range, item.range).length > 0 }) {
            let reveal: NSRange?
            if prefixes.contains(item.start) { continue }
            if item.revealStart >= 0 {
                reveal = NSRange(location: item.revealStart, length: item.revealLength)
            } else {
                var start = 0
                var end = 0
                source.getLineStart(&start, end: nil, contentsEnd: &end, for: NSRange(location: item.start, length: 0))
                reveal = NSRange(location: start, length: end - start)
            }
            let object: Object?
            switch item.kind {
            case .marker, .task:
                let text = NSAttributedString(string: item.value ?? "", attributes: [.font: readingFont, .foregroundColor: color])
                let size = text.size()
                object = Object(content: .label(text), bounds: NSRect(x: 0, y: -4, width: size.width, height: size.height))
            case .math:
                // Quote markers on continuation lines are part of the same replacement.
                coveredUntil = NSMaxRange(item.range)
                let spec = AIMathSpec(source: item.value ?? "", display: false)
                specs.append(spec)
                if let pieces = wrappedFormula(spec, width: width, range: item.range, index: position) {
                    next.append(contentsOf: pieces)
                    continue
                }
                object = formula(spec, width: width)
            case .image:
                let indent = pictureIndents[item.start] ?? 0
                object = image(item.value, alternative: layout.imageAlternativeText?[item.start], width: max(1, width - indent - 14), inline: true)
                if object == nil { unreadable(item.range) }
                if let object, case .image = object.content,
                   let photo = MarkdownPicture(item.range, in: source, standalone: false, indent: indent) { photos.append(photo) }
            default: object = nil
            }
            if item.kind == .hidden || object != nil {
                next.append(Decoration(range: item.range, reveal: reveal, object: object,
                                       formulaIndex: item.kind == .math ? position : nil))
            }
        }
        next.append(contentsOf: tableDecorations(layout.tables ?? [], width: width))
        pictures.rebuild(photos)
        decorations = next.sorted { $0.range.location < $1.range.location }
        math.request(specs)
        applyReveal(refresh: true, formerly: old, reusing: prefix)
        refreshTip()
    }

    private func completeLineRange(for range: NSRange, in source: NSString) -> NSRange? {
        guard range.location >= 0, range.length > 0, NSMaxRange(range) <= source.length else { return nil }
        var start = 0
        var end = 0
        source.getLineStart(&start, end: nil, contentsEnd: &end, for: range)
        // A quote or list prefix keeps its inline renderer and reveals the markers together.
        let last = NSMaxRange(range)
        guard start <= range.location, end >= last else { return nil }
        let before = NSRange(location: start, length: range.location - start)
        let after = NSRange(location: last, length: end - last)
        guard before.length == 0 || source.substring(with: before).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              after.length == 0 || source.substring(with: after).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return NSRange(location: start, length: end - start)
    }

    private var viewportWidth: CGFloat {
        let aperture = textView.enclosingScrollView?.contentSize.width ?? textView.bounds.width
        return max(20, aperture - textView.textContainerInset.width * 2 - container.lineFragmentPadding * 2 - 1)
    }

    struct BlockMargin {
        var markerEdge: CGFloat = 0
        var inset: CGFloat = 0
        var marker: String?
        var edges: [CGFloat] = []
    }
    private var richMargins = [Int: BlockMargin]()

    private func blockMargin(_ block: MarkdownEditorLayout.Block, width: CGFloat) -> BlockMargin {
        let header = storage.mutableString.lineRange(for: NSRange(location: block.start, length: 0))
        let containers = layout?.blocks.filter { $0.start < NSMaxRange(header) && NSMaxRange($0.range) > block.start } ?? []
        let quotes = containers.filter { $0.kind == .quote }
        let listed = quotes.filter { $0.level > 0 }.count
        let outside = quotes.count - listed
        let outer = MarkdownListedQuote.outerIndent(outside)
        let edge = CGFloat(block.level) * 36 + outer
        let inset = min(width - 20, edge + CGFloat(listed) * 21.24)
        let marker = containers.last { $0.kind == .listItem && $0.start >= block.start }?.value
        let edges = (0..<outside).map { MarkdownListedQuote.guideEdge($0) - 3 }
            + (0..<listed).map { edge - 3 + CGFloat($0) * 21.24 }
        return BlockMargin(markerEdge: min(inset, edge), inset: inset, marker: marker, edges: edges)
    }

    private func tableDecorations(_ tables: [MarkdownEditorLayout.Table], width: CGFloat) -> [Decoration] {
        let old = tableViews
        tableViews = [:]
        var result: [Decoration] = []
        for table in tables where NSMaxRange(table.range) <= storage.length {
            let view = old[table.start] ?? MarkdownNativeTable(frame: .zero, edits: tableEdits)
            tableViews[table.start] = view
            view.body = textView
            view.presentation = self
            view.editingMode = cellEditing
            view.captureSourceSelection = { [weak self] in self?.captureTableSelection?() }
            view.onApplyEdit = { [weak self] start, expected, patch, replacement, _, selection in
                guard let self, let current = layout?.tables?.first(where: { $0.start == start }) else { return false }
                editingTable = current
                defer { editingTable = nil }
                return applyRawTablePatch?(start, expected, patch, replacement, selection) == true
            }
            view.onReturn = { [weak self] end, before in self?.returnToDocument?(end, before) }
            view.onHistory = { [weak self] redo in _ = self?.performHistory(redo: redo, fromCell: true) }
            view.onDocumentContextMenu = { [weak self] point in self?.onTableContextMenu?(point) }
            view.onError = { [weak self] problem in self?.onError?(problem) }
            view.loadImage = { [weak self] path in self?.localImage(path) }
            view.onSizeChanged = nil
            if let block = atomicBlocks.first(where: { $0.kind == .table && $0.start == table.start }) {
                let margin = block.value == nil ? BlockMargin() : blockMargin(block, width: width)
                view.margin = margin
            }
            view.display(table, width: width - view.margin.inset, palette: Palette(dark: dark), font: readingFont, verified: !unverifiedTables.contains(table.start))
            view.onSizeChanged = { [weak self] in self?.refreshDecorations() }
            let bounds = NSRect(x: 0, y: -2, width: width, height: view.preferredHeight)
            result.append(Decoration(range: table.range, reveal: nil, object: Object(content: .table(view), bounds: bounds)))
        }
        for (location, view) in old where tableViews[location] !== view {
            if tableViews[location] == nil { unverifiedTables.remove(location) }
            view.retire()
            view.removeFromSuperview()
        }
        return result
    }

    private func image(_ path: String?, alternative: String?, width: CGFloat, inline: Bool = false) -> Object? {
        guard let path else { return nil }
        let url = localImageURL(path)
        if let url, let asset = loadLocalImage(url) {
            let loaded = asset.image
            let ratio = min(1, width / loaded.size.width)
            let size = NSSize(width: loaded.size.width * ratio, height: loaded.size.height * ratio)
            return Object(content: .image(loaded), bounds: NSRect(x: 0, y: -4, width: size.width + (inline ? 6 : 0), height: size.height), animation: asset.animation)
        }
        guard url == nil else { return nil }
        let caption = "[图片] " + (alternative ?? "")
        let text = NSAttributedString(string: caption, attributes: [.font: readingFont, .foregroundColor: color])
        let size = text.boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin]).size
        return Object(content: .imageCaption(text), bounds: NSRect(x: 0, y: -3, width: min(width, ceil(size.width)), height: ceil(size.height)))
    }

    private func localImage(_ path: String) -> NSImage? {
        localImageURL(path).flatMap(loadLocalImage)?.image
    }

    private func localImageURL(_ path: String) -> URL? {
        guard !path.isEmpty, let url = URL(string: path, relativeTo: URL(fileURLWithPath: sourcePath)), url.isFileURL,
              url.host?.isEmpty != false || url.host == "localhost" else { return nil }
        return url
    }

    private func loadLocalImage(_ url: URL) -> PictureAsset? {
        let key = url.standardizedFileURL.path as NSString
        guard let loaded = images.object(forKey: key) ?? PictureAsset(url) else { return nil }
        images.countLimit = 64
        images.setObject(loaded, forKey: key)
        return loaded
    }

    // One source range owns all TeX slices. Use existing character positions
    // as control glyphs so no break characters enter the editable string.
    private func wrappedFormula(_ spec: AIMathSpec, width: CGFloat, range: NSRange, index: Int) -> [Decoration]? {
        let size = readingFont.pointSize
        let count = math.markdownSlices(spec, exceeding: width, fontSize: size)
        guard count > 1, count <= range.length else { return nil }
        let source = storage.mutableString
        let end = NSMaxRange(range)
        var start = range.location
        var result = [Decoration]()
        for part in 0..<count {
            guard start < end else { return nil }
            let piece = math.attachment(spec, color: color, slice: part, fontSize: size)
            guard let image = piece.image, piece.bounds.width <= width else { return nil }
            var next = NSMaxRange(source.rangeOfComposedCharacterSequence(at: start))
            if part + 1 == count { next = end }
            while next < end && (source.character(at: next) == 13 || source.character(at: next) == 10) { next += 1 }
            guard next <= end else { return nil }
            result.append(Decoration(range: NSRange(location: start, length: next - start), reveal: range,
                                     object: Object(content: .image(image), bounds: piece.bounds), formulaIndex: index))
            start = next
        }
        return result
    }

    // A label and its equation share one box in reading and editing modes.
    // Reserve the tag before sizing the TeX image so neither covers the other.
    private final class EquationScroll {
        let width: CGFloat
        let limit: CGFloat
        var offset: CGFloat = 0
        init(width: CGFloat, natural: CGFloat) {
            self.width = width
            limit = natural - width
        }
        var thumb: CGFloat { min(width, max(24, width * width / (width + limit))) }
        var travel: CGFloat { width - thumb }
        var left: CGFloat { offset * travel / limit }
    }

    private var equationDrag: (scroll: EquationScroll, frame: NSRect, anchor: CGFloat)?

    private func equationHit(_ point: NSPoint) -> (EquationScroll, NSRect)? {
        if let scroll = sourcePreview?.object.overflow, let frame = previewFrame(), frame.contains(point) {
            return (scroll, frame)
        }
        let origin = textView.textContainerOrigin
        let glyph = manager.glyphIndex(for: NSPoint(x: point.x - origin.x, y: point.y - origin.y), in: container)
        guard manager.isValidGlyphIndex(glyph) else { return nil }
        let index = manager.characterIndexForGlyph(at: glyph)
        guard let object = objects[index], let scroll = object.overflow else { return nil }
        let frame = objectFrame(from: index, bounds: object.bounds)
        return frame.contains(point) ? (scroll, frame) : nil
    }

    func beginAutoScroll(_ event: NSEvent, in scrollView: NSScrollView) -> Bool {
        guard event.buttonNumber == 2, event.modifierFlags.intersection([.command, .control, .shift, .option]).isEmpty else { return false }
        guard let window = scrollView.window else { return false }
        let local = event.window == nil ? window.convertPoint(fromScreen: event.locationInWindow) : event.locationInWindow
        let point = textView.convert(local, from: nil)
        if let layout = verifiedLayout, !layout.inlines.isEmpty {
            let origin = textView.textContainerOrigin
            let position = NSPoint(x: point.x - origin.x, y: point.y - origin.y)
            let glyph = manager.glyphIndex(for: position, in: container)
            if manager.isValidGlyphIndex(glyph),
               linkTarget(at: point, local: position, glyph: glyph, hit: manager.characterIndexForGlyph(at: glyph), layout: layout) != nil {
                return false
            }
        }
        var fragment = code.autoScroll(at: point)
        if fragment == nil, let (scroll, frame) = equationHit(point), scroll.limit > 0.5 {
            fragment = .init(destination: { [weak scroll] dx in
                guard let scroll else { return nil }
                let x = min(scroll.limit, max(0, scroll.offset + dx))
                return abs(x - scroll.offset) > 0.001 ? x : nil
            }, scrollTo: { [weak self, weak scroll] x in
                scroll?.offset = x
                self?.textView.setNeedsDisplay(frame)
            })
        }
        return ReadingAutoScroll.begin(event, in: scrollView, profile: .markdown, fragment: fragment,
                                       onFirstMovement: { [weak self] in self?.cancelPasteReveal() })
    }

    func fragmentPan(at point: NSPoint) -> ((CGFloat) -> Void)? {
        if let codePan = code.pan(at: point) { return codePan }
        guard !objects.isEmpty || sourcePreview != nil, let (scroll, frame) = equationHit(point) else { return nil }
        return { [weak self, weak scroll] dx in
            guard let scroll else { return }
            scroll.offset = min(scroll.limit, max(0, scroll.offset + dx))
            self?.textView.setNeedsDisplay(frame)
        }
    }

    func wheelEquation(at point: NSPoint, delta: CGFloat) -> Bool {
        guard let (scroll, frame) = equationHit(point) else { return false }
        scroll.offset = min(scroll.limit, max(0, scroll.offset - delta))
        textView.setNeedsDisplay(frame)
        return true
    }

    func beginEquationDrag(at point: NSPoint) -> Bool {
        guard let (scroll, frame) = equationHit(point), point.y >= frame.maxY - 12,
              point.x < frame.minX + scroll.width, scroll.travel > 0 else { return false }
        let x = point.x - frame.minX - scroll.left
        equationDrag = (scroll, frame, (0...scroll.thumb).contains(x) ? x : scroll.thumb / 2)
        return dragEquation(to: point, finished: false)
    }

    func dragEquation(to point: NSPoint, finished: Bool) -> Bool {
        guard let (scroll, frame, anchor) = equationDrag else { return false }
        if finished { equationDrag = nil }
        scroll.offset = min(scroll.limit, max(0, (point.x - frame.minX - anchor) * scroll.limit / scroll.travel))
        textView.setNeedsDisplay(frame)
        return true
    }

    private func displayFormula(_ spec: AIMathSpec, tag: String?, width: CGFloat) -> Object? {
        guard let body = formula(spec, width: .greatestFiniteMagnitude), case let .image(image) = body.content else { return nil }
        if tag == nil && image.size.width <= width { return body }
        let label = tag.map { value in
            let font = NSFont(name: "CambriaMath", size: readingFont.pointSize)
                ?? NSFont(name: "TimesNewRomanPSMT", size: readingFont.pointSize) ?? readingFont
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            style.alignment = .right
            return NSAttributedString(string: "(" + value + ")", attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
        }
        let labelSize = label?.size() ?? .zero
        let reserve = min(ceil(labelSize.width) + 2, width * 0.5)
        let available = label == nil ? width : max(1, width - reserve - 12)
        let scroll = image.size.width > available ? EquationScroll(width: available, natural: image.size.width) : nil
        let height = ceil(max(body.bounds.height, labelSize.height))
        let size = NSSize(width: width, height: height + (scroll == nil ? 0 : 12))
        let composed = NSImage(size: size, flipped: true) { [color] box in
            let mid = box.minY + height / 2
            let ink = NSRect(x: box.minX - (scroll?.offset ?? 0), y: mid - image.size.height / 2, width: image.size.width, height: image.size.height)
            NSGraphicsContext.saveGraphicsState()
            NSRect(x: box.minX, y: box.minY, width: available, height: height).clip()
            image.draw(in: ink, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
            label?.draw(in: NSRect(x: box.maxX - reserve, y: mid - labelSize.height / 2, width: reserve, height: ceil(labelSize.height)))
            if let scroll {
                let track = NSRect(x: box.minX, y: box.maxY - 9, width: available, height: 6)
                color.withAlphaComponent(0.11).setFill()
                NSBezierPath(roundedRect: track, xRadius: 3, yRadius: 3).fill()
                let thumb = NSRect(x: track.minX + scroll.left, y: track.minY, width: scroll.thumb, height: 6)
                color.withAlphaComponent(0.55).setFill()
                NSBezierPath(roundedRect: thumb, xRadius: 3, yRadius: 3).fill()
            }
            return true
        }
        composed.cacheMode = .never
        return Object(content: .image(composed), bounds: NSRect(origin: NSPoint(x: 0, y: -4), size: size), overflow: scroll)
    }

    private func formula(_ spec: AIMathSpec, width: CGFloat) -> Object? {
        guard !spec.source.isEmpty else { return nil }
        let attachment = math.attachment(spec, color: color, maximumWidth: width, fontSize: readingFont.pointSize)
        guard let image = attachment.image else { return nil }
        return Object(content: .image(image), bounds: attachment.bounds)
    }

    private func applyReveal(refresh: Bool = false, formerly old: [Decoration] = [], reusing prefix: Int = 0) {
        pictures.moved(caret)
        var shows = IndexSet()
        var preview: SourcePreview?
        for (index, decoration) in decorations.enumerated() {
            if let picture = pictures.pictures[decoration.range.location], let object = decoration.object {
                if pictures.showsSource(picture, at: caret) {
                    shows.insert(index)
                    preview = SourcePreview(end: picture.end, selection: picture.label, indent: picture.indent,
                                            width: object.bounds.width - (picture.standalone ? 0 : 6), object: object)
                }
                continue
            }
            if let range = decoration.reveal, caret >= range.location, caret <= NSMaxRange(range) {
                shows.insert(index)
                if decoration.displayFormula, let object = decoration.object {
                    let body = displayCaret(range)
                    preview = SourcePreview(end: NSMaxRange(range), selection: NSRange(location: body, length: 0),
                                            indent: richMargins[range.location]?.inset ?? 0, width: object.bounds.width, object: object)
                }
            }
        }
        guard refresh || shows != revealed else { return }
        sourcePreview = preview
        var changed: [NSRange] = []
        if refresh {
            // Invalidating a stable hidden heading forces TextKit to lay out
            // every paragraph between that heading and the caret again.
            var stable = 0
            while stable < min(old.count, decorations.count),
                  NSMaxRange(old[stable].range) <= prefix,
                  old[stable].object == nil, decorations[stable].object == nil,
                  old[stable].range == decorations[stable].range,
                  !revealed.contains(stable), !shows.contains(stable) {
                stable += 1
            }
            changed = old.dropFirst(stable).map(\.range) + decorations.dropFirst(stable).map(\.range)
            hidden = codePrefixes
            codePadding.removeAll()
            for frame in code.frames where !frame.continuation.isEmpty && NSMaxRange(frame.range) > prefix {
                changed.append(frame.range)
            }
            objects.removeAll(keepingCapacity: true)
            for (index, decoration) in decorations.enumerated() where !shows.contains(index) { showDecoration(decoration) }
        } else {
            for index in revealed.subtracting(shows) { showDecoration(decorations[index]); changed.append(decorations[index].range) }
            for index in shows.subtracting(revealed) {
                let item = decorations[index]
                codePadding.remove(item.range.location)
                hidden.remove(integersIn: item.range.location..<NSMaxRange(item.range))
                objects.removeValue(forKey: item.range.location)
                changed.append(item.range)
            }
        }
        revealed = shows
        let source = storage.string as NSString
        var lines = IndexSet()
        for range in changed where range.location < source.length {
            let clipped = NSIntersectionRange(range, NSRange(location: 0, length: source.length))
            manager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: clipped)
            let line = source.lineRange(for: clipped)
            lines.insert(integersIn: line.location..<NSMaxRange(line))
        }
        for index in shows where refresh || !changed.isEmpty {
            let range = decorations[index].range
            manager.addTemporaryAttribute(.foregroundColor, value: color.withAlphaComponent(0.60), forCharacterRange: range)
        }
        // TextKit lays out a paragraph at a time. A neighbouring collapsed
        // formula can join the changed row to an earlier physical paragraph.
        if !refresh {
            for decoration in decorations.reversed() where decoration.formulaIndex != nil {
                let range = decoration.range
                if lines.contains(NSMaxRange(range) - 1), !lines.contains(range.location) {
                    let line = source.lineRange(for: range)
                    lines.insert(integersIn: line.location..<NSMaxRange(line))
                }
            }
        }
        lines.rangeView.forEach { invalidate(NSRange(location: $0.lowerBound, length: $0.count)) }
        textView.needsDisplay = true
        schedulePlacement()
    }

    private func showDecoration(_ decoration: Decoration) {
        let range = decoration.range
        if let object = decoration.object { objects[range.location] = object }
        if decoration.object == nil, decoration.reveal != nil, range.location < storage.length,
           storage.mutableString.character(at: range.location) == 96 {
            codePadding.insert(range.location)
        }
        let start = range.location + (decoration.object == nil ? 0 : 1)
        hidden.insert(integersIn: start..<NSMaxRange(range))
    }

    private func invalidate(_ range: NSRange) {
        manager.invalidateGlyphs(forCharacterRange: range, changeInLength: 0, actualCharacterRange: nil)
        manager.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
    }

    private func refreshKeepingViewport() {
        let anchor = MarkdownSourceViewport.capture(in: textView)
        refreshDecorations()
        anchor?.restore(in: textView)
    }

    // Draw over the visible text only. The tip owns no view, hit target or document height.
    private struct FormulaTip {
        let range: NSRange
        let source: String
        let pieces: [NSImage]
        let error: NSAttributedString?
    }
    private var tip: FormulaTip?
    private var tipBounds = NSRect.zero

    private func refreshTip() {
        let selection = textView.selectedRange()
        guard caret >= 0, !needsLayout, textView.isEditable, textView.selectedRanges.count == 1,
              let layout, let index = revealed.first(where: { decorations[$0].formulaIndex != nil }),
              let position = decorations[index].formulaIndex, layout.inlines.indices.contains(position),
              let value = layout.inlines[position].value, caret > layout.inlines[position].start,
              NSMaxRange(selection) <= NSMaxRange(layout.inlines[position].range) else {
            if tip != nil { tip = nil; textView.needsDisplay = true }
            return
        }
        let item = layout.inlines[position]
        let spec = AIMathSpec(source: value, display: false)
        guard math.hasResolved(spec) else { tip = nil; return }
        if tip?.range == item.range, tip?.source == value { textView.needsDisplay = true; return }
        let pieces = math.markdownPreviewPieces(spec, color: .white)
        let error = pieces.isEmpty ? NSAttributedString(string: "公式暂时无法排版",
            attributes: [.foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 13)]) : nil
        tip = FormulaTip(range: item.range, source: value, pieces: pieces, error: error)
        textView.needsDisplay = true
    }

    private func drawTip() {
        tipBounds = .zero
        guard let tip, caret >= 0, textView.window?.firstResponder === textView else { return }
        let visible = textView.visibleRect.insetBy(dx: textView.textContainerInset.width + 4, dy: 4)
        guard visible.width > 36, visible.height > 54 else { return }
        let origin = textView.textContainerOrigin
        let glyphs = manager.glyphRange(forBoundingRectWithoutAdditionalLayout:
            visible.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
        guard glyphs.length > 0 else { return }
        var rows: [NSRect] = []
        var line = NSRect.null, sourceRows = NSRect.null
        manager.enumerateLineFragments(forGlyphRange: glyphs) { [manager] _, used, _, glyphs, _ in
            let characters = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            let rect = used.offsetBy(dx: origin.x, dy: origin.y)
            if rect.width > 0 { rows.append(rect) }
            if NSIntersectionRange(characters, tip.range).length > 0 {
                sourceRows = sourceRows.union(rect)
                if NSLocationInRange(self.caret, characters) || NSMaxRange(characters) == self.caret { line = rect }
            }
        }
        guard !line.isNull, line.intersects(visible) else { return }
        let rowHeight = tip.pieces.map { $0.size.height }.max() ?? tip.error?.size().height ?? 0
        let full = visible.width - 20
        func arrange(_ width: CGFloat) -> (NSSize, [NSPoint]) {
            if let error = tip.error { return (error.size(), []) }
            var x: CGFloat = 0, y: CGFloat = 0, widest: CGFloat = 0
            var positions = [NSPoint]()
            for image in tip.pieces {
                if x > 0 && x + image.size.width > width { x = 0; y += rowHeight + 5 }
                positions.append(NSPoint(x: x, y: y))
                x += image.size.width
                widest = max(widest, x)
            }
            return (NSSize(width: widest, height: y + rowHeight), positions)
        }
        let below = sourceRows.maxY + 3
        var (content, points) = arrange(full)
        let anchor = line.midX
        func left(_ y: CGFloat, _ height: CGFloat) -> CGFloat {
            var x = visible.minX
            for row in rows where row.maxY > y && row.minY < y + height { x = max(x, row.maxX + 12) }
            return x
        }
        // Try the line end, then gaps above and below, including wrapped continuations.
        for gap in [-1, 0, 27, 54, 81, 108] {
            for above in [false, true] {
                if gap < 0 && (above || sourceRows.height > line.height + 1) { continue }
                let initial = min(visible.height / 2, content.height + 12)
                let y = gap < 0 ? line.midY - initial / 2 : above ? sourceRows.minY - 3 - initial - CGFloat(gap) : below + CGFloat(gap)
                if y < visible.minY || y + initial > visible.maxY { continue }
                let x = left(y, initial)
                let available = visible.maxX - x - 20
                if available < content.width && tip.pieces.count > 1 && available >= max(200, full * 0.4) {
                    let (size, positions) = arrange(available)
                    if size.width <= available && size.height + 12 <= visible.height / 2 &&
                        y + size.height + 12 <= visible.maxY && left(y, size.height + 12) <= x {
                        content = size
                        points = positions
                    }
                }
                guard content.width <= available, content.height + 12 <= visible.height / 2 else { continue }
                let start = max(x, min(visible.maxX - content.width - 20, anchor - content.width / 2 - 10))
                tipBounds = NSRect(x: start, y: y, width: content.width + 20, height: content.height + 12)
                break
            }
            if !tipBounds.isEmpty { break }
        }
        let zoom = min(1, full / max(1, content.width), (visible.height / 2 - 12) / max(1, content.height))
        if tipBounds.isEmpty {
            let w = content.width * zoom + 20, h = content.height * zoom + 12
            let y = [below, sourceRows.minY - h - 3, line.maxY + 3, line.minY - h - 3]
                .first { $0 >= visible.minY && $0 + h <= visible.maxY }
            guard let y else { return }
            tipBounds = NSRect(x: max(visible.minX, min(visible.maxX - w, anchor - w / 2)), y: y, width: w, height: h)
        }
        let box = NSBezierPath(roundedRect: tipBounds, xRadius: 5, yRadius: 5)
        NSColor(white: dark ? 0.18 : 0.13, alpha: 1).setFill()
        box.fill()
        NSColor(white: 0.52, alpha: 0.6).setStroke()
        box.stroke()
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let transform = NSAffineTransform()
        transform.translateX(by: tipBounds.minX + 10, yBy: tipBounds.minY + 6)
        transform.scale(by: zoom)
        transform.concat()
        tip.error?.draw(at: .zero)
        for (image, point) in zip(tip.pieces, points) {
            image.draw(in: NSRect(origin: point, size: image.size), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    func draw(in dirtyRect: NSRect) {
        defer {
            if let preview = sourcePreview, case let .image(image) = preview.object.content,
               let frame = previewFrame(), frame.intersects(dirtyRect) {
                preview.object.animation?.display(in: textView, rect: frame)
                image.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            if tip != nil { drawTip() } else { tipBounds = .zero }
            drawFootnote(in: dirtyRect)
        }
        if !code.frames.isEmpty {
            for frame in code.visible(dirtyRect) {
                if let margin = frame.margin { drawMargin(margin, code.bounds(frame).offsetBy(dx: -frame.inset, dy: 0)) }
            }
        }
        guard !objects.isEmpty || !quotedRows.isEmpty else { return }
        let origin = textView.textContainerOrigin
        let local = dirtyRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let visibleGlyphs = manager.glyphRange(forBoundingRect: local, in: container)
        let visible = manager.characterRange(forGlyphRange: visibleGlyphs, actualGlyphRange: nil)
        if !quotedRows.isEmpty {
            let scale = textView.window?.backingScaleFactor ?? 1
            let guide = Palette(dark: dark).guide
            manager.enumerateLineFragments(forGlyphRange: visibleGlyphs) { [self] rect, _, _, glyphs, _ in
                let index = manager.characterIndexForGlyph(at: glyphs.location)
                let start = storage.mutableString.lineRange(for: NSRange(location: index, length: 0)).location
                guard let quote = quotedRows[start] else { return }
                let base = origin.x + container.lineFragmentPadding
                guide.setFill()
                for level in 0..<quote.depth {
                    let x = level < quote.outer ? MarkdownListedQuote.guideEdge(level) : quote.listEdge + CGFloat(level - quote.outer) * 21.24
                    drawGuide(x: base + x - 3, top: origin.y + rect.minY, bottom: origin.y + rect.maxY, scale: scale)
                }
                if let marker = quote.marker, index <= NSMaxRange(quote.range) {
                    let text = NSAttributedString(string: marker, attributes: [.font: readingFont, .foregroundColor: color])
                    let baseline = origin.y + rect.minY + manager.location(forGlyphAt: glyphs.location).y
                    text.draw(at: NSPoint(x: base + quote.listEdge - 8 - text.size().width, y: baseline - readingFont.ascender))
                }
            }
        }
        for (start, object) in objects where NSLocationInRange(start, visible) {
            let frame = objectFrame(from: start, bounds: object.bounds)
            if let margin = richMargins[start] { drawMargin(margin, frame.offsetBy(dx: -margin.inset, dy: 0), lineAt: start) }
            switch object.content {
            case let .image(image):
                var bounds = frame
                var opacity: CGFloat = 1
                if let photo = pictures.pictures[start] {
                    if !photo.standalone { bounds.origin.x += 2; bounds.size.width -= 6 }
                    if NSIntersectionRange(textView.selectedRange(), photo.range) == photo.range { opacity = 0.62 }
                }
                object.animation?.display(in: textView, rect: bounds)
                image.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: opacity, respectFlipped: true, hints: nil)
            case let .label(text): text.draw(in: frame)
            case let .imageCaption(text): text.draw(with: frame, options: [.usesLineFragmentOrigin])
            case let .table(view):
                drawMargin(view.margin, frame, lineAt: start, markerTop: view.markerTop)
            case .rule:
                color.withAlphaComponent(0.25).setFill()
                NSRect(x: frame.minX, y: frame.midY, width: frame.width, height: 1).fill()
            }
        }
    }

    // Adjacent fragments must share the same device-pixel boundary at fractional line heights.
    private func drawGuide(x: CGFloat, top: CGFloat, bottom: CGFloat, scale: CGFloat) {
        let first = (top * scale).rounded() / scale
        let last = (bottom * scale).rounded() / scale
        NSRect(x: (x * scale).rounded() / scale, y: first, width: 3, height: last - first).fill()
    }

    private func drawMargin(_ margin: BlockMargin, _ frame: NSRect, lineAt start: Int? = nil, markerTop: CGFloat? = nil) {
        if !margin.edges.isEmpty {
            Palette(dark: dark).guide.setFill()
            let scale = textView.window?.backingScaleFactor ?? 1
            // The attachment can be shorter than its line. Include the space reserved for the baseline.
            let line = start.map { offset in
                manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: offset), effectiveRange: nil)
                    .offsetBy(dx: 0, dy: textView.textContainerOrigin.y)
            } ?? frame
            for edge in margin.edges where edge < margin.inset {
                drawGuide(x: frame.minX + edge, top: line.minY, bottom: line.maxY, scale: scale)
            }
        }
        if let marker = margin.marker {
            let label = NSAttributedString(string: marker, attributes: [.font: readingFont, .foregroundColor: color])
            let edge = margin.markerEdge
            label.draw(at: NSPoint(x: frame.minX + edge - label.size().width - 8, y: frame.minY + (markerTop ?? 6)))
        }
    }

    private func displayCaret(_ range: NSRange) -> Int {
        let source = storage.mutableString
        let opening = source.lineRange(for: NSRange(location: range.location, length: 0))
        var at = min(NSMaxRange(opening), NSMaxRange(range))
        if richMargins[range.location] != nil {
            at += MarkdownEditing.displayPrefixLength(source, opening: range.location, body: at)
        }
        return at
    }

    private func objectFrame(from start: Int, bounds: NSRect) -> NSRect {
        let glyph = manager.glyphIndexForCharacter(at: start)
        let line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let location = manager.location(forGlyphAt: glyph)
        let origin = textView.textContainerOrigin
        let point = NSPoint(x: origin.x + line.minX + location.x + (richMargins[start]?.inset ?? 0), y: origin.y + line.minY + location.y - bounds.maxY)
        return NSRect(origin: point, size: bounds.size)
    }

    private func schedulePlacement() {
        guard !tableViews.isEmpty, placing == nil else { return }
        placing = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            placing = nil
            placeTables()
        }
    }

    private var tools: MarkdownTableTools?

    func showTools(for table: MarkdownNativeTable, alignment: String?, palette: Palette) {
        if tools == nil { tools = MarkdownTableTools() }
        tools?.display(table, in: textView, alignment: alignment, palette: palette)
    }

    func hideTools(for table: MarkdownNativeTable) {
        guard tools?.owner === table else { return }
        tools?.owner = nil
        tools?.removeFromSuperview()
    }

    private func placeTables() {
        guard textView.window != nil else { return }
        let origin = textView.textContainerOrigin
        let room = textView.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y).insetBy(dx: 0, dy: -90)
        let glyphs = manager.glyphRange(forBoundingRect: room, in: container)
        let visible = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        for (index, table) in tableViews {
            if let object = objects[index], NSLocationInRange(index, visible) || table.isEditing {
                if table.superview !== textView { textView.addSubview(table) }
                var frame = objectFrame(from: index, bounds: object.bounds)
                let inset = min(table.margin.inset, max(0, frame.width - 20))
                frame.origin.x += inset
                frame.size.width -= inset
                table.frame = frame
                if table.isEditing { table.updateTools() }
            } else { table.removeFromSuperview() }
        }
    }

    // Reserve space below the source row without introducing an extra caret stop.
    var previewCaretBottom: CGFloat? { previewFrame().map { $0.minY - 5 } }

    private func previewFrame() -> NSRect? {
        guard let preview = sourcePreview else { return nil }
        let glyph = manager.glyphIndexForCharacter(at: preview.end - 1)
        let line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let origin = textView.textContainerOrigin
        let size = preview.object.bounds.size
        return NSRect(x: origin.x + container.lineFragmentPadding + preview.indent,
                      y: origin.y + line.maxY - size.height, width: preview.width, height: size.height)
    }

    private var noteTracking: NSTrackingArea?
    private var noteHover: Task<Void, Never>?
    private var noteTip: (text: NSAttributedString, frame: NSRect)?

    private func trackFootnotes(_ enabled: Bool) {
        guard enabled != (noteTracking != nil) else { return }
        if let area = noteTracking {
            textView.removeTrackingArea(area)
            noteTracking = nil
            closeFootnote()
        } else {
            let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .inVisibleRect, .activeInKeyWindow],
                                      owner: self, userInfo: nil)
            textView.addTrackingArea(area)
            noteTracking = area
        }
    }

    @objc(mouseEntered:) func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    @objc(mouseExited:) func mouseExited(with event: NSEvent) { closeFootnote() }

    private var hoverPoint = NSPoint.zero
    private var hoverDeadline = ContinuousClock.now

    @objc(mouseMoved:) func mouseMoved(with event: NSEvent) {
        if noteTip != nil { closeFootnote() }
        hoverPoint = textView.convert(event.locationInWindow, from: nil)
        hoverDeadline = .now + .milliseconds(400)
        guard noteHover == nil else { return }
        noteHover = Task { [weak self] in
            while let deadline = self?.hoverDeadline, deadline > .now {
                do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            }
            guard !Task.isCancelled, let self else { return }
            self.noteHover = nil
            guard self.textView.window?.isKeyWindow == true else { return }
            _ = self.previewFootnote(at: self.hoverPoint)
        }
    }

    private func closeFootnote() {
        noteHover?.cancel()
        noteHover = nil
        if let noteTip { textView.setNeedsDisplay(noteTip.frame.insetBy(dx: -1, dy: -1)) }
        noteTip = nil
    }

    private func previewFootnote(at point: NSPoint) -> Bool {
        guard noteTracking != nil, let layout = verifiedLayout, textView.visibleRect.contains(point) else { return false }
        let origin = textView.textContainerOrigin
        let local = NSPoint(x: point.x - origin.x, y: point.y - origin.y)
        let glyph = manager.glyphIndex(for: local, in: container)
        guard manager.isValidGlyphIndex(glyph),
              manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).contains(local) else { return false }
        let hit = manager.characterIndexForGlyph(at: glyph)
        let source = storage.mutableString
        guard hit < source.length else { return false }
        let line = source.lineRange(for: NSRange(location: hit, length: 0))
        let left = source.range(of: "[^", options: [.literal, .backwards],
                                range: NSRange(location: line.location, length: min(hit + 2, NSMaxRange(line)) - line.location)).location
        guard left != NSNotFound, left == line.location || source.character(at: left - 1) != 92,
              !atomicBlocks.contains(where: { NSLocationInRange(left, $0.range) }),
              !layout.inlines.contains(where: { ($0.kind == .math || $0.kind == .code) && NSLocationInRange(left, $0.range) }) else { return false }
        let right = source.range(of: "]", options: .literal,
                                 range: NSRange(location: left + 2, length: NSMaxRange(line) - left - 2)).location
        guard right != NSNotFound, right > left + 2, hit <= right,
              right + 1 == source.length || source.character(at: right + 1) != 58 else { return false }
        let key = source.substring(with: NSRange(location: left, length: right - left + 1)) + ":"
        guard let body = footnoteDefinition(key, in: source) else { return false }
        let visible = textView.visibleRect.insetBy(dx: 5, dy: 5)
        guard visible.width > 48, visible.height > 36 else { return false }
        let text = NSAttributedString(string: body, attributes: [.font: readingFont, .foregroundColor: color])
        let size = text.boundingRect(with: NSSize(width: min(520, visible.width - 24), height: .greatestFiniteMagnitude),
                                     options: [.usesLineFragmentOrigin, .usesFontLeading]).size
        let width = ceil(size.width) + 24
        let height = min(visible.height, ceil(size.height) + 16)
        let x = min(point.x, visible.maxX - width)
        let y = point.y + height + 20 <= visible.maxY ? point.y + 20 : max(visible.minY, point.y - height - 12)
        let frame = NSRect(x: max(visible.minX, x), y: y, width: width, height: height)
        noteTip = (text, frame)
        textView.setNeedsDisplay(frame.insetBy(dx: -1, dy: -1))
        return true
    }

    private func footnoteDefinition(_ key: String, in source: NSString) -> String? {
        var from = 0
        while from < source.length {
            let match = source.range(of: key, options: [.caseInsensitive, .literal],
                                     range: NSRange(location: from, length: source.length - from))
            if match.location == NSNotFound { break }
            from = NSMaxRange(match)
            let row = source.lineRange(for: match)
            guard source.substring(with: NSRange(location: row.location, length: match.location - row.location))
                .allSatisfy({ $0 == " " }), !atomicBlocks.contains(where: { NSLocationInRange(match.location, $0.range) }) else { continue }
            var body = source.substring(with: NSRange(location: from, length: NSMaxRange(row) - from))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            var next = NSMaxRange(row)
            while next < source.length {
                let range = source.lineRange(for: NSRange(location: next, length: 0))
                next = NSMaxRange(range)
                let line = source.substring(with: range).trimmingCharacters(in: .newlines)
                if line.isEmpty { continue }
                guard line.hasPrefix("    ") || line.hasPrefix("\t") else { break }
                body += "\n" + line.drop(while: { $0.isWhitespace })
            }
            return body.isEmpty ? nil : body
        }
        return nil
    }

    private func drawFootnote(in dirty: NSRect) {
        guard let tip = noteTip, dirty.intersects(tip.frame) else { return }
        let box = NSBezierPath(roundedRect: tip.frame, xRadius: 5, yRadius: 5)
        NSColor(white: dark ? 0.18 : 0.99, alpha: 1).setFill()
        box.fill()
        color.withAlphaComponent(0.35).setStroke()
        box.stroke()
        tip.text.draw(with: tip.frame.insetBy(dx: 12, dy: 8), options: [.usesLineFragmentOrigin, .usesFontLeading])
    }

    private func linkTarget(at point: NSPoint, local: NSPoint, glyph: Int, hit: Int, layout: MarkdownEditorLayout) -> String? {
        // TextKit returns the next insertion point on the right half of a glyph.
        // Hit-test the rendered character so adjacent spaces cannot open a link.
        guard let link = layout.inlines.first(where: { $0.kind == .link && NSLocationInRange(hit, $0.range) }),
              let href = link.value, !href.isEmpty else { return nil }
        if let object = objects[hit], pictures.pictures[hit] != nil {
            guard objectFrame(from: hit, bounds: object.bounds).contains(point) else { return nil }
        } else {
            let bounds = manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
            guard bounds.contains(local) else { return nil }
        }
        return href
    }

    func openLink(at point: NSPoint) -> Bool {
        closeFootnote()
        if previewFootnote(at: point) { return true }
        if let preview = sourcePreview, case let .image(image) = preview.object.content,
           previewFrame()?.contains(point) == true {
            AIImagePreview.present(image: image, alternative: storage.mutableString.substring(with: preview.selection),
                                   from: textView, dark: dark, animation: preview.object.animation)
            return true
        }
        guard let layout = verifiedLayout else { return false }
        let origin = textView.textContainerOrigin
        let local = NSPoint(x: point.x - origin.x, y: point.y - origin.y)
        let glyph = manager.glyphIndex(for: local, in: container)
        guard manager.isValidGlyphIndex(glyph) else { return false }
        let hit = manager.characterIndexForGlyph(at: glyph)
        guard !codeCharacters.contains(hit),
              !layout.inlines.contains(where: { $0.kind == .code && NSLocationInRange(hit, $0.range) }) else { return false }
        if let codeEditor, let revealEquationLine {
            let source = storage.mutableString
            if hit < source.length {
                let formula = layout.inlines.first { $0.kind == .math && NSLocationInRange(hit, $0.range) }
                let scope = formula?.range ?? source.lineRange(for: NSRange(location: hit, length: 0))
                if let target = codeEditor.referenceTarget(source, range: scope, column: formula == nil ? hit - scope.location : -1) {
                    revealEquationLine(target)
                    return true
                }
            }
        }
        guard let href = linkTarget(at: point, local: local, glyph: glyph, hit: hit, layout: layout) else {
            guard let photo = pictures.pictures[hit], let object = objects[hit],
                  case let .image(image) = object.content,
                  objectFrame(from: hit, bounds: object.bounds).contains(point) else { return false }
            AIImagePreview.present(image: image, alternative: storage.mutableString.substring(with: photo.label),
                                   from: textView, dark: dark, animation: object.animation)
            return true
        }
        guard let url = URL(string: href), let scheme = url.scheme else {
            guard let followLocalLink else { return false }
            followLocalLink(href)
            return true
        }
        guard ["http", "https", "mailto"].contains(scheme.lowercased()) else { return false }
        return NSWorkspace.shared.open(url)
    }

    func taskIndex(at point: NSPoint) -> Int? {
        guard !needsLayout, textView.isEditable, !textView.hasMarkedText() else { return nil }
        let origin = textView.textContainerOrigin
        let glyph = manager.glyphIndex(for: NSPoint(x: point.x - origin.x, y: point.y - origin.y), in: container)
        guard manager.isValidGlyphIndex(glyph) else { return nil }
        let start = manager.characterIndexForGlyph(at: glyph)
        guard let object = objects[start], case .label = object.content,
              objectFrame(from: start, bounds: object.bounds).contains(point),
              let item = layout?.inlines.first(where: { $0.start == start && $0.kind == .task }) else { return nil }
        let index = NSMaxRange(item.range) - 2
        let source = storage.mutableString
        guard index > start, index + 1 < source.length, source.character(at: index - 1) == 91,
              source.character(at: index + 1) == 93, [32, 88, 120].contains(source.character(at: index)) else { return nil }
        return index
    }

    func revealObject(at point: NSPoint) -> Bool {
        if let preview = sourcePreview, previewFrame()?.contains(point) == true {
            textView.window?.makeFirstResponder(textView)
            textView.setSelectedRange(preview.selection)
            return true
        }
        let origin = textView.textContainerOrigin
        let glyph = manager.glyphIndex(for: NSPoint(x: point.x - origin.x, y: point.y - origin.y), in: container)
        guard manager.isValidGlyphIndex(glyph) else { return false }
        let index = manager.characterIndexForGlyph(at: glyph)
        guard let object = objects[index], objectFrame(from: index, bounds: object.bounds).contains(point) else { return false }
        switch object.content {
        case .image, .imageCaption, .rule:
            textView.window?.makeFirstResponder(textView)
            let formula = layout?.inlines.first { $0.kind == .math && NSLocationInRange(index, $0.range) }
            let display = atomicBlocks.first { $0.kind == .math && $0.start == index }
            let target = display.map { displayCaret($0.range) } ?? index
            textView.setSelectedRange(pictures.pictures[index]?.label ?? formula?.body(in: storage.mutableString) ?? NSRange(location: target, length: 0))
            updateCaret()
            return true
        case .label, .table:
            return false
        }
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties props: UnsafePointer<NSLayoutManager.GlyphProperty>, characterIndexes indexes: UnsafePointer<Int>,
                       font: NSFont, forGlyphRange range: NSRange) -> Int {
        let characters = UnsafeBufferPointer(start: indexes, count: range.length)
        guard characters.contains(where: { hidden.contains($0) || objects[$0] != nil }) else { return 0 }
        var properties = Array(UnsafeBufferPointer(start: props, count: range.length))
        var rendered = Array(UnsafeBufferPointer(start: glyphs, count: range.length))
        for (index, character) in characters.enumerated() {
            if hidden.contains(character) && !codePadding.contains(character) {
                properties[index].insert(.null)
                rendered[index] = 0
            } else if objects[character] != nil || codePadding.contains(character) {
                properties[index].insert(.controlCharacter)
                rendered[index] = 0xffff
            }
        }
        properties.withUnsafeBufferPointer { flags in
            rendered.withUnsafeBufferPointer { shapes in
                layoutManager.setGlyphs(shapes.baseAddress!, properties: flags.baseAddress!, characterIndexes: indexes, font: font, forGlyphRange: range)
            }
        }
        return range.length
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction,
                       forControlCharacterAt index: Int) -> NSLayoutManager.ControlCharacterAction {
        if codePadding.contains(index) { return .whitespace }
        if hidden.contains(index) { return .zeroAdvancement }
        return objects[index] != nil ? .whitespace : action
    }

    func layoutManager(_ layoutManager: NSLayoutManager, boundingBoxForControlGlyphAt glyphIndex: Int,
                       for textContainer: NSTextContainer, proposedLineFragment proposedRect: NSRect,
                       glyphPosition: NSPoint, characterIndex: Int) -> NSRect {
        if codePadding.contains(characterIndex) { return NSRect(x: 0, y: 0, width: Self.codeInset, height: 0) }
        guard var bounds = objects[characterIndex]?.bounds else { return .zero }
        // TextKit hit testing must cover the right edge of the indented object.
        if let margin = richMargins[characterIndex] { bounds.size.width += margin.inset }
        return bounds
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldSetLineFragmentRect lineFragment: UnsafeMutablePointer<NSRect>,
                       lineFragmentUsedRect used: UnsafeMutablePointer<NSRect>, baselineOffset baseline: UnsafeMutablePointer<CGFloat>,
                       in textContainer: NSTextContainer, forGlyphRange glyphRange: NSRange) -> Bool {
        guard glyphRange.length > 0 else { return false }
        let characters = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        guard characters.location < storage.length, !codeCharacters.contains(characters.location) else { return false }
        var ascent = baseline.pointee
        var descent = lineFragment.pointee.height - baseline.pointee
        for (start, object) in objects where NSLocationInRange(start, characters) {
            ascent = max(ascent, object.bounds.maxY)
            descent = max(descent, -object.bounds.minY)
        }
        let source = storage.mutableString
        let first = source.character(at: characters.location)
        var minimum: CGFloat = 27
        if first == 10 || first == 13 {
            // Test only the neighboring line breaks, even in a long uninterrupted paragraph.
            let i = characters.location
            let before = i > 1 && source.character(at: i - 1) == 10 && source.character(at: i - 2) == 13 ? i - 2 : i - 1
            let after = i + (first == 13 && i + 1 < source.length && source.character(at: i + 1) == 10 ? 2 : 1)
            func breakAt(_ position: Int) -> Bool {
                guard position >= 0 && position < source.length else { return true }
                let unit = source.character(at: position)
                return unit == 10 || unit == 13
            }
            if i > 0 && breakAt(i - 1) && (!breakAt(before - 1) || !breakAt(after)) { minimum = 24 }
        }
        let extra = max(0, minimum - ascent - descent)
        ascent += extra / 2
        descent += extra / 2
        if let preview = sourcePreview, NSLocationInRange(preview.end - 1, characters) {
            descent += preview.object.bounds.height + 5
        }
        guard ascent + descent > lineFragment.pointee.height else { return false }
        baseline.pointee = ascent
        lineFragment.pointee.size.height = ascent + descent
        used.pointee.size.height = ascent + descent
        return true
    }
}
