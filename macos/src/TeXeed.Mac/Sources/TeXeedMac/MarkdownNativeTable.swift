import AppKit

@MainActor final class MarkdownAnnotationSelection {
    let resolve: () -> NSRange?
    init(_ resolve: @escaping () -> NSRange?) { self.resolve = resolve }
}

@MainActor protocol MarkdownAnnotationHost: AnyObject {
    var isAnnotationMarking: Bool { get }
    var annotate: (([NSRange]) -> Void)? { get }
    var cancelAnnotation: (() -> Void)? { get }
    func appendTableAnnotations(to menu: NSMenu, selection: MarkdownAnnotationSelection?, table: NSRange)
}

/// A read-only TextKit table with one editable cell backed by the document's undo manager.
@MainActor
final class MarkdownNativeTable: NSView, NSTextViewDelegate, TeXeedWindowContextMenu, ReadingDragSurface {
    var captureSourceSelection: (() -> MarkdownTableSelection?)?
    var onApplyEdit: ((Int, String, NSRange, String, String, MarkdownTableSelection?) -> Bool)?
    var onReturn: ((Int, Bool) -> Void)?
    var onDocumentContextMenu: ((NSPoint) -> NSMenu?)?
    var onHistory: ((Bool) -> Void)?
    var onSizeChanged: (() -> Void)?
    var onError: ((String) -> Void)?
    var loadImage: ((String) -> NSImage?)?
    var editingMode: MarkdownCellEditing = .unavailable

    private(set) var preferredHeight: CGFloat = 0
    var margin = MarkdownTextPresentation.BlockMargin()
    private(set) var markerTop: CGFloat?
    var isEditing: Bool { active != nil }

    fileprivate struct Address: Hashable {
        let row: Int
        let column: Int
    }

    fileprivate enum Operation {
        case edit(Address, String, MarkdownTableSelection?)
        case undo(Bool)
    }

    private struct CellResult: Decodable {
        struct Replacement: Decodable { let start: Int; let length: Int; let text: String }
        let edit: Replacement
        let source: String
        let cells: [[String]]
        let liveCell: MarkdownEditorLayout.Table.Cell?
    }

    private let surface = MarkdownTableSurface()
    private lazy var input = makeInput()
    private let math = AIReadingMath()
    private lazy var table = AIReadingTable(textView: surface, equalColumns: true)
    private var model: MarkdownEditorLayout.Table?
    private var sourceFont = NSFont.systemFont(ofSize: 15)
    private var palette = Palette(dark: true)
    private var availableWidth: CGFloat = 0
    private var hasMedia = false
    private var ranges: [[NSRange]] = []
    private var active: Address? {
        didSet { if active == nil { presentation?.hideTools(for: self) } }
    }
    private var updatingInput = false
    private var reservedHeight: CGFloat = 0
    private let edits: MarkdownTableEditQueue
    private var pendingSizeNotification = false
    private var retryDrafts: [Address: String] = [:]

    weak var body: NSTextView?
    weak var presentation: MarkdownTextPresentation?
    private var prose: MarkdownTableProse?
    private var farProse: MarkdownTableProse?
    private var verticalX: CGFloat?

    private func verticalOffset(_ address: Address, up: Bool) -> Int {
        guard let x = verticalX, let box = rect(for: address) else { return 0 }
        let local = surface.convert(NSPoint(x: x, y: 0), from: nil).x
        if local <= box.minX { return 0 }
        if local >= box.maxX { return cell(at: address)?.editingText.utf16.count ?? 0 }
        return hitOffset(address, NSPoint(x: local, y: up ? box.maxY - 6 : box.minY + 6))
    }

    private func verticalProse(_ side: MarkdownTableProse, up: Bool, entering: Bool) -> Bool {
        guard let body, let window, let x = verticalX else { return false }
        let caret = body.firstRect(forCharacterRange: NSRange(location: side.position, length: 0), actualRange: nil)
        let y = window.convertPoint(fromScreen: caret.origin).y + caret.height * (entering ? 0.5 : up ? 1.5 : -0.5)
        let point = body.convert(NSPoint(x: x, y: y), from: nil)
        var target = body.characterIndexForInsertion(at: point)
        if !entering && up != side.before {
            let edge = body.firstRect(forCharacterRange: NSRange(location: side.edge, length: 0), actualRange: nil)
            if abs(edge.midY - caret.midY) < 1 { return false }
        }
        if !entering && (up ? target >= side.position : target <= side.position) { target = side.limit }
        side.move(to: target)
        body.scrollRangeToVisible(NSRange(location: side.position, length: 0))
        return true
    }

    private func adjacent(_ before: Bool, anchor: Int? = nil, entry: Int? = nil) -> MarkdownTableProse? {
        guard let model, let body, let presentation else { return nil }
        return MarkdownTableProse(view: body, table: model.range, blocks: presentation.atomicBlocks,
                                  before: before, embedded: margin.inset > 0, anchor: anchor, entry: entry)
    }

    private func edge(_ before: Bool) -> Address? {
        guard let model, !model.rows.isEmpty, !model.columns.isEmpty else { return nil }
        return before ? Address(row: 0, column: 0) : Address(row: model.rows.count - 1, column: model.columns.count - 1)
    }

    func focusFirstCell(header: Bool) {
        activate(Address(row: header ? 0 : 1, column: 0), selectAll: false)
    }

    func enterFromBody(before: Bool, anchor: Int?, entry: Int, x: CGFloat?) -> Bool {
        guard let destination = edge(before), window != nil else { return false }
        let side = anchor == nil ? nil : adjacent(before, anchor: anchor, entry: entry)
        if anchor != nil && side == nil { return false }
        if active != destination && !activate(destination, selectAll: false) { return false }
        clearSpan()
        let count = input.string.utf16.count
        var offset = before || side != nil ? 0 : count
        verticalX = x
        if x != nil { offset = verticalOffset(destination, up: !before) }
        if let side {
            // AppKit may still be displaying the raw drag range over the pipe rows.
            body?.setSelectedRange(NSRange(location: side.position, length: 0))
            prose = side
            side.highlight()
            select(to: destination, offset: offset, anchor: before ? 0 : count)
        } else {
            input.setSelectedRange(NSRange(location: min(offset, count), length: 0))
        }
        return true
    }

    func dragFromBody(before: Bool, anchor: Int, point: NSPoint) -> Bool {
        guard let body, enterFromBody(before: before, anchor: anchor, entry: anchor, x: nil) else { return false }
        let local = surface.convert(point, from: body)
        let start = before ? 0 : input.string.utf16.count
        gesture = .text(start)
        trackPointer(local, finished: false)
        gesture = nil
        return true
    }

    private func leaveToBody(_ anchor: Int, _ position: Int) {
        deactivate(returning: false)
        presentation?.restoreBodySelection?(anchor, position)
    }

    private func releaseProse() {
        prose?.clear()
        farProse?.clear()
        prose = nil
        farProse = nil
    }

    private func extendOutside(before: Bool, anchor: Int, word: Bool = false, point: NSPoint? = nil) -> Bool {
        guard let target = edge(before), let cell = cell(at: target) else { return false }
        if let origin = prose, origin.fromBody && origin.before == before {
            let position = point.flatMap { p in body?.characterIndexForInsertion(at: p) } ?? origin.entry
            leaveToBody(origin.position, position)
            return true
        }
        guard let side = adjacent(before) else { return false }
        if prose?.fromBody == true {
            farProse?.clear()
            farProse = side
        } else {
            releaseProse()
            side.atTableEdge = side.nested && point == nil && verticalX == nil && !word
            prose = side
        }
        select(to: target, offset: before ? 0 : cell.editingText.utf16.count, anchor: anchor)
        if let point, let body { side.move(to: body.characterIndexForInsertion(at: point)) }
        else if verticalX != nil { _ = verticalProse(side, up: before, entering: true) }
        return true
    }

    private func stepOutside(_ key: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        guard let origin = prose else { return false }
        let back = key == 123 || key == 126
        if flags.isEmpty {
            if origin.before == back { leaveToBody(origin.position, origin.position) }
            else if let farProse { leaveToBody(farProse.position, farProse.position) }
            else {
                let destination = origin.fromBody ? span?.endCell : nil
                let offset = origin.fromBody ? span?.offset ?? (origin.before ? NSMaxRange(input.selectedRange()) : input.selectedRange().location)
                                            : span?.anchor ?? localAnchor ?? 0
                clearSpan()
                if let destination { activate(destination, selectAll: false) }
                input.setSelectedRange(NSRange(location: min(offset, input.string.utf16.count), length: 0))
            }
            return true
        }
        guard flags == .shift || flags == [.control, .shift],
              let moving = farProse ?? (origin.fromBody ? nil : origin) else { return false }
        if key >= 125 {
            moving.atTableEdge = false
            if verticalProse(moving, up: back, entering: false) { return true }
            moving.clear()
            if farProse != nil { farProse = nil } else { prose = nil }
            if let target = edge(moving.before) {
                let anchor = span?.anchor ?? localAnchor ?? 0
                select(to: target, offset: verticalOffset(target, up: back), anchor: anchor)
            }
            return true
        }
        // Embedded tables have distinct stops at the cell edge and the paragraph separator.
        if moving === origin, moving.nested, moving.position == moving.edge, flags == .shift,
           (back == moving.before) == moving.atTableEdge {
            moving.atTableEdge.toggle()
            return true
        }
        moving.atTableEdge = false
        if back != moving.before && moving.position == moving.edge {
            moving.clear()
            if farProse != nil { farProse = nil } else { prose = nil }
        } else {
            moving.step(back: back, word: flags.contains(.control))
            body?.scrollRangeToVisible(NSRange(location: moving.position, length: 0))
        }
        return true
    }

    private func replaceBoundary(_ value: String, next: MarkdownCellEditor.Snapshot?) -> Bool {
        guard let prose, let model, let presentation else { return false }
        let source = prose.source
        let start = model.start
        let end = NSMaxRange(model.range)
        guard end <= source.length, source.substring(with: model.range).utf16.elementsEqual(model.source.utf16) else { return false }
        let continuation = (prose.before ? prose : farProse)?.continuation ?? ""
        let insertion = value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\n", with: (model.source.contains("\r\n") ? "\r\n" : "\n") + continuation)
        let range: NSRange
        let replacement: String
        let caret: Int
        var retained: MarkdownEditorLayout.Table?
        if let farProse {
            let lower = min(prose.position, farProse.position)
            range = NSRange(location: lower, length: abs(prose.position - farProse.position))
            replacement = insertion
            caret = lower + insertion.utf16.count
        } else if let next, prose.before {
            let gap = NSRange(location: prose.edge, length: start - prose.edge)
            let removeGap = !prose.nested && insertion.isEmpty && prose.position == prose.limit && prose.limit == 0 &&
                (gap.length == 2 && source.substring(with: gap) == "\n\n" ||
                 gap.length == 4 && source.substring(with: gap) == "\r\n\r\n")
            range = NSRange(location: prose.position, length: end - prose.position)
            replacement = insertion + (removeGap ? "" : source.substring(with: gap)) + next.source
            caret = prose.position + insertion.utf16.count
        } else if let next {
            var through = prose.position
            if !prose.nested && through > prose.edge && through < source.length {
                let gap = source.substring(with: NSRange(location: through, length: min(4, source.length - through)))
                if gap.hasPrefix("\r\n\r\n") { through += 4 }
                else if gap.hasPrefix("\n\n") { through += 2 }
            }
            range = NSRange(location: start, length: through - start)
            replacement = next.source + source.substring(with: NSRange(location: end, length: prose.edge - end))
            caret = start + next.source.utf16.count
            retained = next.table(at: start)
        } else { return false }
        guard presentation.replaceBoundary(range, expected: source, replacement: replacement, caret: caret, table: retained)
        else { return false }
        clearSpan(redraw: false)
        if let retained, let next {
            self.model = retained
            active = nil
            activate(Address(row: next.row, column: next.column), selectAll: false)
            input.setSelectedRange(NSRange(location: min(next.caret ?? 0, input.string.utf16.count), length: 0))
        } else {
            presentation.restoreBodySelection?(caret, caret)
        }
        return true
    }

    private struct Span {
        let anchor: Int
        let endCell: Address
        let offset: Int
    }

    private enum Gesture {
        case text(Int)
        case reorder(Address, Bool, NSPoint)
    }

    private var span: Span?
    private var gesture: Gesture?
    private var dragDestination: Address?
    private var localAnchor: Int?

    private func index(_ address: Address) -> Int {
        address.row * (model?.columns.count ?? 0) + address.column
    }

    fileprivate func clearSpan(redraw: Bool = true) {
        localAnchor = nil
        releaseProse()
        verticalX = nil
        guard span != nil else { return }
        span = nil
        if redraw { render(); updateTools() }
    }

    private func select(to end: Address, offset: Int, anchor: Int) {
        guard let active, let target = cell(at: end) else { return }
        let position = max(0, min(offset, target.editingText.utf16.count))
        let boundary = end == active ? position : index(end) < index(active) ? 0 : input.string.utf16.count
        input.setSelectedRange(NSRange(location: min(anchor, boundary), length: abs(anchor - boundary)))
        localAnchor = anchor
        let old = span?.endCell
        span = active == end ? nil : Span(anchor: anchor, endCell: end, offset: position)
        if old != span?.endCell { render(); updateTools() }
        else if span != nil { highlight() }
        if let range = cellRange(end) { table.reveal(range) }
    }

    private func highlight() {
        guard let active, let manager = surface.layoutManager else { return }
        let color = NSColor.selectedTextBackgroundColor
        if let span, let range = cellRange(span.endCell) {
            let forward = index(active) < index(span.endCell)
            let n = min(span.offset, range.length - 1)
            manager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: range)
            let selected = NSRange(location: range.location + (forward ? 0 : n), length: forward ? n : range.length - 1 - n)
            if selected.length > 0 { manager.addTemporaryAttribute(.backgroundColor, value: color, forCharacterRange: selected) }
        }
    }

    private func extend(_ key: UInt16, word: Bool) -> Bool {
        guard let active, let model else { return false }
        let back = key == 123 || key == 126
        let vertical = key >= 125
        let selection = input.selectedRange()
        let prior = localAnchor.flatMap { $0 == selection.location || $0 == NSMaxRange(selection) ? $0 : nil }
        let anchor = span?.anchor ?? prior ?? (back ? NSMaxRange(selection) : selection.location)
        let end = span?.endCell ?? active
        let text = (end == active ? input.string : cell(at: end)?.editingText ?? "") as NSString
        let offset = span?.offset ?? (anchor == selection.location ? NSMaxRange(selection) : selection.location)
        guard offset <= text.length, anchor <= input.string.utf16.count else { return false }
        if !vertical && (back ? offset > 0 : offset < text.length) {
            let next = MarkdownTableProse.step(text, offset, back: back, word: word)
            select(to: end, offset: next, anchor: anchor)
            return true
        }
        if vertical, verticalX == nil, let window {
            let rect = input.firstRect(forCharacterRange: NSRange(location: min(offset, input.string.utf16.count), length: 0), actualRange: nil)
            verticalX = window.convertPoint(fromScreen: rect.origin).x
        }
        if vertical && end == active && !input.onBoundaryLine(offset, up: back) {
            localAnchor = anchor
            return false
        }
        let next = index(end) + (back ? -1 : 1)
        let width = model.columns.count
        guard (0..<(model.rows.count * width)).contains(next) else {
            return extendOutside(before: back, anchor: anchor, word: word) || span != nil
        }
        let address = Address(row: next / width, column: next % width)
        let length = cell(at: address)?.editingText.utf16.count ?? 0
        select(to: address, offset: back ? length : 0, anchor: anchor)
        if vertical { select(to: address, offset: verticalOffset(address, up: back), anchor: anchor) }
        return true
    }

    private func hitOffset(_ address: Address, _ point: NSPoint) -> Int {
        if active == address {
            var local = input.convert(point, from: surface)
            // Tall neighbors leave padding below the last line. Keep the pointer's horizontal position.
            if let manager = input.layoutManager, let container = input.textContainer {
                let bottom = max(manager.usedRect(for: container).maxY, manager.extraLineFragmentUsedRect.maxY)
                local.y = min(local.y, input.textContainerOrigin.y + max(0, bottom - 2))
            }
            return min(input.string.utf16.count, input.characterIndexForInsertion(at: local))
        }
        guard let range = cellRange(address) else { return 0 }
        return max(0, min(range.length - 1, surface.characterIndexForInsertion(at: point) - range.location))
    }

    private var pendingPress: (point: NSPoint, shift: Bool)?

    func dragScrollTarget(at point: NSPoint, hit: NSView) -> ReadingDragGesture.Target? {
        guard hit === surface || (active != nil && hit === input),
              active == nil || !input.isComposing, let outer = body?.enclosingScrollView else { return nil }
        return .init(surface: self, vertical: outer, horizontal: table.hasHorizontalScroller ? table : nil, text: nil)
    }

    func readingDragDidMove(finished: Bool) {
        // A late TeX result can relayout the table after the pointer stops.
        if finished, table.hasHorizontalScroller { table.scrollHorizontally(to: table.contentView.bounds.minX) }
    }

    func readingDragDidStart() {
        pendingPress = nil
        gesture = nil
        presentation?.cancelPasteReveal()
    }

    fileprivate func beginMouse(_ event: NSEvent) -> Bool {
        pendingPress = nil
        guard active == nil || !input.isComposing else { return false }
        gesture = nil
        let point = surface.convert(event.locationInWindow, from: nil)
        let shift = event.modifierFlags.contains(.shift)
        // A second button can turn this press into a pan before a cell opens.
        if (window as? TeXeedWindow)?.awaitingReadingChord(on: self) == true, address(at: point) != nil {
            pendingPress = (point, shift)
            return true
        }
        return beginPointer(point, shift: shift)
    }

    fileprivate func followMouse(_ event: NSEvent, finished: Bool) -> Bool {
        if let press = pendingPress {
            pendingPress = nil
            guard beginPointer(press.point, shift: press.shift) else { return true }
        }
        guard gesture != nil else { return false }
        let point = surface.convert(event.locationInWindow, from: nil)
        if finished, annotationHost?.isAnnotationMarking == true {
            trackPointer(point, finished: false)
            if let range = annotationRange() { annotationHost?.annotate?([range]) }
        }
        trackPointer(point, finished: finished)
        return true
    }

    private func beginPointer(_ point: NSPoint, shift: Bool) -> Bool {
        guard let address = address(at: point), let box = rect(for: address) else { return false }
        if shift, let active {
            let anchor = span?.anchor ?? localAnchor ?? input.selectedRange().location
            if active != address { select(to: address, offset: 0, anchor: anchor) }
            select(to: address, offset: hitOffset(address, point), anchor: anchor)
            gesture = .text(anchor)
            return true
        }
        clearSpan()
        let column = address.row == 0 && point.y - box.minY <= 5
        let row = address.column == 0 && address.row > 0 && point.x - box.minX <= 6
        if active != address {
            guard activate(address, selectAll: false, pointer: point) else { return false }
        } else if !column && !row {
            input.setSelectedRange(NSRange(location: hitOffset(address, point), length: 0))
            window?.makeFirstResponder(input)
        }
        let reorder = (column || row) && annotationHost?.isAnnotationMarking != true
        gesture = reorder ? .reorder(address, column, point) : .text(input.selectedRange().location)
        return true
    }

    private func trackPointer(_ point: NSPoint, finished: Bool) {
        guard let gesture, let active else { return }
        defer { if finished { self.gesture = nil } }
        switch gesture {
        case .text(let anchor):
            guard !finished else { return }
            guard let address = address(at: point) else {
                if let body, point.y < 0 || point.y > surface.bounds.maxY {
                    _ = extendOutside(before: point.y < 0, anchor: anchor, point: body.convert(point, from: surface))
                }
                return
            }
            if prose?.fromBody != true { releaseProse() }
            farProse?.clear()
            farProse = nil
            if address != active && span?.endCell != address { select(to: address, offset: 0, anchor: anchor) }
            select(to: address, offset: hitOffset(address, point), anchor: anchor)
        case let .reorder(from, column, start):
            let target = hypot(point.x - start.x, point.y - start.y) >= 4 ? address(at: point) : nil
            let destination = !column && target?.row == 0 ? nil : target
            if finished {
                let redraw = dragDestination != nil
                dragDestination = nil
                if let destination {
                    let delta = column ? destination.column - from.column : destination.row - from.row
                    if delta != 0 { change(column ? .moveColumn : .moveRow, delta: delta) }
                }
                if redraw { render() }
            } else if dragDestination != destination {
                dragDestination = destination
                render()
            }
        }
    }

    private struct CellRange {
        let first: Int
        let start: Int
        let last: Int
        let end: Int
    }

    private func selectionRange() -> CellRange? {
        guard let active, retryDrafts.isEmpty, let origin = cell(at: active),
              origin.text.utf16.elementsEqual(input.sourceText.utf16) else { return nil }
        let selection = input.selectedRange()
        let end = span?.endCell ?? active
        guard let target = cell(at: end) else { return nil }
        func sourceIndex(_ text: String, _ position: Int) -> Int {
            text.utf16.prefix(position).reduce(0) { $0 + ($1 == 10 ? 0 : 1) }
        }
        var first = index(active), last = index(end)
        var start = sourceIndex(input.string, span?.anchor ?? selection.location)
        var finish = sourceIndex(target.editingText, span?.offset ?? NSMaxRange(selection))
        if first > last { swap(&first, &last); swap(&start, &finish) }
        return CellRange(first: first, start: start, last: last, end: finish)
    }

    fileprivate func toggleEmphasis(_ operation: MarkdownCellEditor.RangeOperation) {
        guard input.isEditable, !input.isComposing, prose == nil, farProse == nil, let origin = active else { return }
        stageInput()
        guard let previous = model, case let .native(editor) = editingMode, let range = selectionRange() else { return }
        do {
            guard let next = try editor.editRange(previous.source, first: range.first, start: range.start,
                                                  last: range.last, end: range.end, operation: operation, value: ""),
                  let selection = next.selection else { return }
            let width = previous.columns.count
            let backward = index(origin) == range.last && range.first != range.last
            let last = backward ? range.first : range.last
            let destination = Address(row: last / width, column: last % width)
            install(next, previous: previous, moving: false, firstColumn: false, focused: origin)
            guard active == origin, model?.source == next.source, let target = cell(at: destination) else { return }
            // Stored cell offsets exclude the display newline after each <br />.
            func expanded(_ text: String, _ offset: Int) -> Int {
                var result = 0, remaining = offset
                for unit in text.utf16 {
                    if remaining == 0 && unit != 10 && unit != 13 { break }
                    if unit != 10 && unit != 13 { remaining -= 1 }
                    result += 1
                }
                return result
            }
            let a = expanded(input.string, backward ? selection.end : selection.start)
            let b = expanded(target.editingText, backward ? selection.start : selection.end)
            select(to: destination, offset: b, anchor: a)
        } catch {
            onError?(error.localizedDescription)
        }
    }

    fileprivate func selected(_ operation: MarkdownCellEditor.RangeOperation, value: String = "") -> Bool {
        guard let model, case let .native(editor) = editingMode, let range = selectionRange() else { return false }
        do {
            if farProse != nil { return replaceBoundary(value, next: nil) }
            let mixed = prose?.atTableEdge == false
            guard let next = try editor.editRange(model.source, first: range.first, start: range.start, last: range.last,
                                                  end: range.end, operation: operation, value: mixed && prose?.before == true ? "" : value) else { return false }
            if mixed { return replaceBoundary(value, next: next) }
            install(next, previous: model, moving: false, firstColumn: false)
            return true
        } catch {
            onError?(error.localizedDescription)
            return false
        }
    }

    fileprivate var hasSpan: Bool { span != nil || prose != nil }

    private var compositionOffset = 0
    fileprivate func captureCompositionOffset() {
        let selection = input.selectedRange()
        compositionOffset = localAnchor == selection.location ? NSMaxRange(selection) : selection.location
    }

    fileprivate func restoreCompositionAnchor() {
        guard let active, let cell = cell(at: active) else { return }
        setInput(cell.editingText, preservingSelection: false)
        if let span { select(to: span.endCell, offset: span.offset, anchor: span.anchor) }
        else if let prose {
            let anchor = localAnchor ?? 0
            let offset = prose.fromBody ? compositionOffset : (prose.before ? 0 : cell.editingText.utf16.count)
            select(to: active, offset: offset, anchor: anchor)
        }
    }

    fileprivate func selectEndpoint() {
        guard let span else { clearSpan(); return }
        activate(span.endCell, selectAll: true)
    }

    func pasteCells(from board: NSPasteboard) -> Bool {
        if prose == nil, let html = board.string(forType: .html), html.utf16.count <= 4_000_000,
           html.range(of: "<table", options: .caseInsensitive) != nil,
           selected(.pasteHTML, value: html) { return true }
        if hasSpan, let text = board.string(forType: .string) {
            _ = selected(.replace, value: text)
            return true
        }
        return false
    }

    func copyCells(to board: NSPasteboard) -> Bool {
        guard hasSpan, let model, let range = selectionRange() else { return false }
        // Read the same unescaped fields as SelectedContent, without reparsing for a read-only copy.
        let width = model.columns.count
        let rectangular = prose == nil && (range.first / width == range.last / width ||
            (range.first % width == 0 && range.last % width == width - 1))
        var text = ""
        var html = "<html><body><table><tr>"
        for i in range.first...range.last {
            let column = i % width
            if i > range.first {
                text += column == 0 ? "\r\n" : "\t"
                if rectangular && column == 0 { html += "</tr><tr>" }
            }
            let field = model.rows[i / width][column].text as NSString
            let start = i == range.first ? range.start : 0
            let end = i == range.last ? range.end : field.length
            let value = field.substring(with: NSRange(location: start, length: end - start))
            text += value
            if rectangular {
                let escaped = value.replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
                html += "<td>\(escaped)</td>"
            }
        }
        for side in [prose, farProse].compactMap({ $0 }) where !side.atTableEdge {
            text = side.before ? side.text + "\r\n" + text : text + "\r\n" + side.text
        }
        board.clearContents()
        guard board.setString(text, forType: .string) else { return false }
        if rectangular { board.setString(html + "</tr></table></body></html>", forType: .html) }
        return true
    }

    fileprivate func rangeKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.shift, .control, .option, .command])
        let key = event.keyCode
        if key < 125 || key > 126 || flags != .shift { verticalX = nil }
        if (123...126).contains(key), stepOutside(key, flags: flags) { return true }
        if (123...126).contains(key), flags == .shift || flags == [.shift, .control] {
            return extend(key, word: flags.contains(.control))
        }
        if hasSpan && (key == 51 || key == 117) {
            _ = selected(.replace)
            return true
        }
        if key == 48 || key == 36 || key == 53 || key == 76 { clearSpan() }
        if !hasSpan { localAnchor = nil }
        guard let span, let active else { return false }
        if (123...126).contains(key), flags.isEmpty {
            let takeEnd = (key == 123 || key == 126) == (index(span.endCell) < index(active))
            clearSpan()
            if takeEnd { activate(span.endCell, selectAll: false) }
            input.setSelectedRange(NSRange(location: takeEnd ? span.offset : span.anchor, length: 0))
            return true
        }
        return false
    }

    init(frame frameRect: NSRect, edits: MarkdownTableEditQueue) {
        self.edits = edits
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) { nil }

    func display(_ model: MarkdownEditorLayout.Table, width: CGFloat, palette: Palette, font: NSFont, verified: Bool = true) {
        let previous = self.model
        let width = max(20, width)
        if verified || previous == nil {
            self.model = model
        } else if let previous, previous.source.utf16.elementsEqual(model.source.utf16) {
            self.model = .init(start: model.start, source: previous.source, columns: previous.columns, rows: previous.rows)
        }
        let styleChanged = self.palette.dark != palette.dark || sourceFont != font
        let shapeChanged = self.model.map { current in
            previous?.source.utf16.elementsEqual(current.source.utf16) != true
        } ?? false
        let mediaWidthChanged = hasMedia && abs(availableWidth - width) >= 0.5
        self.palette = palette
        sourceFont = font
        availableWidth = width

        if shapeChanged { clearSpan(redraw: false) }
        if let active, let current = cell(at: active) {
            if !input.isComposing {
                let cellFont = active.row == 0 ? NSFont.systemFont(ofSize: font.pointSize, weight: .semibold) : font
                if input.font != cellFont { input.font = cellFont }
                if input.backgroundColor != palette.editor { input.backgroundColor = palette.editor }
                if input.insertionPointColor != palette.revisionCaret { input.insertionPointColor = palette.revisionCaret }
                if input.textColor != palette.ink { input.textColor = palette.ink }
                input.layer?.borderColor = palette.accent.cgColor
                if verified, draft(at: active) == nil, retryDrafts[active] == nil,
                   !input.string.utf16.elementsEqual(current.editingText.utf16) {
                    setInput(current.editingText, preservingSelection: true)
                }
            }
        } else if active != nil {
            // Undo can remove the row that owned the focused input.
            let restoreBody = window?.firstResponder === input
            deactivate(returning: false)
            if restoreBody, let body { body.window?.makeFirstResponder(body) }
        }
        if shapeChanged || styleChanged || mediaWidthChanged || ranges.isEmpty { render() }
        else {
            table.resize(to: width)
            placeLayout()
        }
    }

    func retire() {
        pendingPress = nil
        if active != nil { input.removeFromSuperview() }
        clearSpan(redraw: false)
        active = nil
        math.onReady = nil
        edits.remove(self)
    }

    override func layout() {
        super.layout()
        table.place(in: NSRect(origin: .zero, size: bounds.size))
        _ = positionInput()
    }

    private var annotationHost: MarkdownAnnotationHost? { body as? MarkdownAnnotationHost }

    private func annotationRange() -> NSRange? {
        guard case let .native(editor) = editingMode, let model, let range = selectionRange() else { return nil }
        return editor.sourceSelection(model, first: range.first, start: range.start, last: range.last, end: range.end)
    }

    fileprivate func escapeMarking() -> Bool {
        guard annotationHost?.isAnnotationMarking == true else { return false }
        annotationHost?.cancelAnnotation?()
        return true
    }

    func windowContextMenu(at point: NSPoint) -> NSMenu? {
        guard surface.visibleRect.contains(surface.convert(point, from: nil)) else { return nil }
        if active != nil {
            // The outer cell padding belongs to the document even while its field is open.
            let inset = input.textContainerInset
            let field = input.bounds.insetBy(dx: inset.width, dy: inset.height)
            if window?.firstResponder === input, hasSpan || field.contains(input.convert(point, from: nil)) {
                return cellMenu()
            }
            deactivate(returning: false)
        }
        guard let menu = onDocumentContextMenu?(point), let model, let annotationHost else { return nil }
        // Replace the document group, keeping all keyboard editing commands.
        if let boundary = menu.items.firstIndex(where: { $0.isSeparatorItem }) {
            for _ in 0...boundary { menu.removeItem(at: 0) }
        }
        let group = NSMenu()
        annotationHost.appendTableAnnotations(to: group, selection: nil, table: model.range)
        for item in group.items.reversed() { group.removeItem(item); menu.insertItem(item, at: 0) }
        return menu
    }

    private func configure() {
        setAccessibilityLabel("Markdown 表格")
        setAccessibilityIdentifier("TeXeed.MarkdownNativeTable")
        addSubview(table)
        surface.owner = self
        table.setAccessibilityLabel("Markdown 表格")
        math.onReady = { [weak self] _ in self?.render() }
    }

    private func makeInput() -> MarkdownNativeCellInput {
        let input = MarkdownNativeCellInput()
        input.delegate = self
        input.owner = self
        input.isRichText = false
        input.allowsUndo = false
        input.isHorizontallyResizable = false
        input.isVerticallyResizable = false
        input.textContainer?.widthTracksTextView = true
        input.textContainer?.heightTracksTextView = false
        input.textContainer?.containerSize.height = CGFloat.greatestFiniteMagnitude
        input.textContainer?.lineFragmentPadding = 0
        input.textContainerInset = NSSize(width: 8, height: 4)
        input.drawsBackground = true
        input.wantsLayer = true
        input.layer?.borderWidth = 1
        input.isAutomaticQuoteSubstitutionEnabled = false
        input.isAutomaticDashSubstitutionEnabled = false
        input.tableMenu = { [weak self] in self?.cellMenu() }
        input.arrow = { [weak self] key, control in self?.move(key, control: control) }
        input.structure = { [weak self] action, delta in
            self?.change(action, delta: delta, firstColumn: action == .insertBelow)
        }
        input.navigate = { [weak self] step in self?.navigate(step) }
        input.leave = { [weak self] in self?.deactivate(returning: true) }
        input.undoSource = { [weak self] redo in
            guard let self else { return }
            clearSpan()
            stageInput()
            onHistory?(redo)
        }
        input.committedInput = { [weak self] in self?.stageInput() }
        return input
    }

    private func cell(at address: Address) -> MarkdownEditorLayout.Table.Cell? {
        guard let rows = model?.rows, rows.indices.contains(address.row),
              rows[address.row].indices.contains(address.column) else { return nil }
        return rows[address.row][address.column]
    }

    private func cellRange(_ address: Address) -> NSRange? {
        guard ranges.indices.contains(address.row), ranges[address.row].indices.contains(address.column) else { return nil }
        return ranges[address.row][address.column]
    }

    private func rect(for address: Address) -> NSRect? {
        guard let range = cellRange(address), let storage = surface.textStorage,
              let manager = surface.layoutManager, let container = surface.textContainer,
              range.location < storage.length,
              let paragraph = storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle,
              let block = paragraph.textBlocks.first as? NSTextTableBlock else { return nil }
        manager.ensureLayout(for: container)
        let glyph = manager.glyphIndexForCharacter(at: range.location)
        let area = manager.boundsRect(for: block, at: glyph, effectiveRange: nil)
        guard !area.isEmpty else { return nil }
        return area.offsetBy(dx: surface.textContainerOrigin.x, dy: surface.textContainerOrigin.y)
    }

    private func address(at point: NSPoint) -> Address? {
        guard let manager = surface.layoutManager, let container = surface.textContainer,
              let storage = surface.textStorage, storage.length > 0 else { return nil }
        let position = NSPoint(x: point.x - surface.textContainerOrigin.x, y: point.y - surface.textContainerOrigin.y)
        let index = manager.characterIndexForGlyph(at: manager.glyphIndex(for: position, in: container))
        if index < storage.length,
           let style = storage.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle,
           let block = style.textBlocks.first as? NSTextTableBlock {
            let address = Address(row: block.startingRow, column: block.startingColumn)
            if rect(for: address)?.contains(point) == true { return address }
        }
        // TextKit can snap padded edges to the adjacent glyph. Check the actual cell bounds in that row.
        for row in ranges.indices {
            guard let lane = rect(for: Address(row: row, column: 0)), point.y >= lane.minY, point.y <= lane.maxY else { continue }
            for column in ranges[row].indices {
                let address = Address(row: row, column: column)
                if rect(for: address)?.contains(point) == true { return address }
            }
        }
        return nil
    }

    @discardableResult
    private func activate(_ address: Address, selectAll: Bool, pointer: NSPoint? = nil) -> Bool {
        guard cell(at: address) != nil, address != active else { return false }
        if case .unavailable = editingMode {
            onError?("暂时无法编辑表格单元格。你可以切换到 Markdown 源码继续编辑。")
            return false
        }
        stageInput()
        guard let cell = cell(at: address) else { return false }
        clearSpan(redraw: false)
        active = address
        reservedHeight = 0
        let value = draft(at: address) ?? retryDrafts[address] ?? cell.editingText
        input.font = address.row == 0 ? NSFont.systemFont(ofSize: sourceFont.pointSize, weight: .semibold) : sourceFont
        input.alignment = alignment(model?.columns[address.column])
        input.backgroundColor = palette.editor
        input.insertionPointColor = palette.revisionCaret
        input.textColor = palette.ink
        input.layer?.borderColor = palette.accent.cgColor
        input.setAccessibilityLabel("第 \(address.row + 1) 行，第 \(address.column + 1) 列")
        setInput(value, preservingSelection: false)
        if input.superview == nil { surface.addSubview(input) }
        render()
        if let range = cellRange(address) { table.reveal(range) }
        window?.makeFirstResponder(input)
        updateTools()
        let length = value.utf16.count
        if selectAll {
            input.setSelectedRange(NSRange(location: 0, length: length))
        } else {
            let caret = pointer.map { hitOffset(address, $0) }
            input.setSelectedRange(NSRange(location: min(caret ?? length, length), length: 0))
        }
        return true
    }

    private typealias Action = MarkdownCellEditor.Action

    private func move(_ key: UInt16, control: Bool) {
        guard let active, let model else { return }
        let columns = model.columns.count
        let backwards = key == 123 || key == 126
        let distance = control || key < 125 ? 1 : columns
        let next = active.row * columns + active.column + (backwards ? -distance : distance)
        guard (0..<(columns * model.rows.count)).contains(next) else {
            if let side = adjacent(backwards) {
                leaveToBody(side.edge, side.edge)
            } else { deactivate(returning: true, before: backwards) }
            return
        }
        if activate(Address(row: next / columns, column: next % columns), selectAll: false), !backwards {
            input.setSelectedRange(NSRange(location: 0, length: 0))
        }
    }

    // A reverse selection keeps its text editor at the anchor. Structural edits
    // use the first selected cell in document order.
    private var structureTarget: Address? {
        guard let active else { return nil }
        if let end = span?.endCell, index(end) < index(active) { return end }
        return active
    }

    func updateTools() {
        guard case .native = editingMode, let body, superview === body, let model,
              let address = structureTarget, model.columns.indices.contains(address.column),
              window?.firstResponder === input || choosingSize else { return }
        presentation?.showTools(for: self, alignment: model.columns[address.column], palette: palette)
    }

    func performTool(_ button: NSButton) {
        guard active != nil, !input.isComposing, !choosingSize else { return }
        switch button.tag {
        case 0: chooseSize()
        case 1: change(.alignLeft)
        case 2: change(.alignCenter)
        case 3: change(.alignRight)
        case 4:
            let commands = structureMenu()
            commands.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY), in: button)
        case 5: change(.deleteTable)
        default: break
        }
    }

    private func change(_ action: Action, delta: Int = 0, firstColumn: Bool = false) {
        guard let address = structureTarget, !input.isComposing, case let .native(editor) = editingMode else { return }
        stageInput()
        guard let previous = model, retryDrafts.isEmpty else { return }
        let target = (action == .moveRow ? address.row : address.column) + delta
        if action == .moveRow && (address.row == 0 || target <= 0 || target >= previous.rows.count) { return }
        if action == .moveColumn && !previous.columns.indices.contains(target) { return }
        guard let next = editor.restructure(previous.source, action: action, row: address.row,
                                            column: address.column, target: target) else {
            onError?("无法安全调整表格，请检查源码中的分隔符。")
            return
        }
        install(next, previous: previous, moving: span == nil && (action == .moveRow || action == .moveColumn), firstColumn: firstColumn)
    }

    private func install(_ next: MarkdownCellEditor.Snapshot, previous: MarkdownEditorLayout.Table,
                         moving: Bool, firstColumn: Bool, focused: Address? = nil) {
        let selection = input.selectedRange()
        if next.source.utf16.elementsEqual(previous.source.utf16) {
            guard moving || next.caret != nil else { return }
        } else {
            let range = NSRange(location: 0, length: previous.source.utf16.count)
            // Keep the old shape until the document accepts the entire undoable replacement.
            guard onApplyEdit?(previous.start, previous.source, range, next.source, next.source,
                               captureSourceSelection?()) == true else {
                onError?("源文档已改变，未调整表格。")
                return
            }
        }
        clearSpan(redraw: false)
        active = nil
        if next.rows.isEmpty {
            input.removeFromSuperview()
            onReturn?(previous.start, false)
            return
        }
        model = next.table(at: previous.start)
        let destination = focused ?? Address(row: next.row, column: firstColumn ? 0 : next.column)
        guard activate(destination, selectAll: false) else { return }
        if let caret = next.caret {
            input.setSelectedRange(NSRange(location: min(caret, input.string.utf16.count), length: 0))
        } else if moving, NSMaxRange(selection) <= input.string.utf16.count {
            input.setSelectedRange(selection)
        }
    }

    private func cellMenu() -> NSMenu {
        let menu = NSMenu()
        if let model {
            // Freeze the coordinates now. Only parse the table for an actual annotation.
            let selected = selectionRange().flatMap { range -> MarkdownAnnotationSelection? in
                guard case let .native(editor) = editingMode,
                      range.first != range.last || range.start != range.end else { return nil }
                return MarkdownAnnotationSelection {
                    editor.sourceSelection(model, first: range.first, start: range.start, last: range.last, end: range.end)
                }
            }
            annotationHost?.appendTableAnnotations(to: menu, selection: selected, table: model.range)
        }
        let count = menu.items.count
        _ = TeXeedTextContextMenu.editing(input, menu: menu)
        if hasSpan { menu.items.dropFirst(count).prefix(2).forEach { $0.isEnabled = true } }
        guard case .native = editingMode, active != nil, model != nil else { return menu }
        if span != nil {
            menu.addItem(withTitle: "删除所选内容", action: #selector(clearCells), keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "表格", action: nil, keyEquivalent: "").submenu = structureMenu()
        return menu
    }

    @objc private func clearCells() { _ = selected(.replace) }

    private func copyTable(to board: NSPasteboard) -> Bool {
        guard active != nil, !input.isComposing else { return false }
        stageInput()
        guard let model, retryDrafts.isEmpty else { return false }
        board.clearContents()
        return board.setString(model.source, forType: .string)
    }

    @objc private func cutSource() {
        guard let body, body.isEditable, !input.isComposing else { return }
        stageInput()
        let source = body.string as NSString
        guard let model, retryDrafts.isEmpty, let range = MarkdownTableTransfer.removal(model, in: source),
              copyTable(to: .general), self.model?.start == model.start else { return }
        transfer(MarkdownEdit(range, ""), expected: source)
    }

    private func transfer(_ edit: MarkdownEdit, expected: NSString) {
        guard let body, body.isEditable, let presentation, body.string.utf16.elementsEqual((expected as String).utf16) else { return }
        deactivate(returning: false)
        window?.makeFirstResponder(body)
        if presentation.replaceBoundary(edit.range, expected: expected, replacement: edit.text, caret: edit.caret, table: nil) {
            body.scrollRangeToVisible(NSRange(location: edit.caret, length: 0))
        }
    }

    func dragTable(_ down: NSEvent) {
        guard let window, let body, body.isEditable, !input.isComposing,
              case let .native(parser) = editingMode else { return }
        stageInput()
        let source = body.string as NSString
        guard let model, retryDrafts.isEmpty, let removed = MarkdownTableTransfer.removal(model, in: source) else { return }
        let marker = NSBox()
        marker.boxType = .custom
        marker.borderWidth = 0
        marker.fillColor = .controlAccentColor
        defer { marker.removeFromSuperview() }
        NSCursor.closedHand.push()
        defer { NSCursor.pop() }
        var edges: [Int]?
        var point = down.locationInWindow
        func top(_ offset: Int) -> CGFloat {
            if offset == source.length { return body.bounds.maxY }
            let rect = body.firstRect(forCharacterRange: NSRange(location: offset, length: 0), actualRange: nil)
            return body.convert(window.convertFromScreen(rect), from: nil).minY
        }
        // Only track while the button is held. Never leave a scroll timer running after release.
        while window.isKeyWindow && self.window === window && self.model?.start == model.start {
            let event = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .rightMouseDown, .keyDown],
                                         until: Date(timeIntervalSinceNow: 0.02), inMode: .eventTracking, dequeue: true)
            if event?.type == .rightMouseDown || event?.type == .keyDown { return }
            if let event { point = event.locationInWindow }
            let done = event?.type == .leftMouseUp
            if edges == nil && hypot(point.x - down.locationInWindow.x, point.y - down.locationInWindow.y) >= 4 {
                edges = parser.dropEdges(source as String)
                body.addSubview(marker, positioned: .above, relativeTo: nil)
            }
            guard let edges, !edges.isEmpty else { if done { return }; continue }
            var visible = body.visibleRect
            var p = body.convert(point, from: nil)
            marker.isHidden = true
            guard visible.contains(p) else { if done { return }; continue }
            if !done, let clip = body.enclosingScrollView?.contentView {
                let delta = min(0, p.y - visible.minY - 32) + max(0, p.y - visible.maxY + 32)
                if delta != 0 {
                    clip.scroll(to: clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: delta)).origin)
                    visible = body.visibleRect
                    p = body.convert(point, from: nil)
                }
            }
            var lo = 0, hi = edges.count - 1
            while lo < hi {
                let mid = (lo + hi) / 2
                if top(edges[mid]) < p.y { lo = mid + 1 } else { hi = mid }
            }
            if lo > 0 && p.y - top(edges[lo - 1]) < top(edges[lo]) - p.y { lo -= 1 }
            let edge = edges[lo], y = top(edge)
            guard (edge < removed.location || edge > NSMaxRange(removed)),
                  y >= visible.minY - 1, y <= visible.maxY + 1 else { if done { return }; continue }
            if done {
                if let edit = MarkdownTableTransfer.move(model, in: source, to: edge) { transfer(edit, expected: source) }
                return
            }
            marker.frame = NSRect(x: visible.minX, y: min(visible.maxY - 2, max(visible.minY, y - 1)), width: visible.width, height: 2)
            marker.isHidden = false
        }
    }

    @objc private func copySource() {
        if !copyTable(to: .general) { onError?("无法复制表格，请检查当前输入或剪贴板。") }
    }

    private func structureMenu() -> NSMenu {
        let commands = NSMenu(title: "表格")
        guard let active = structureTarget, let model else { return commands }
        commands.autoenablesItems = false
        func add(_ title: String, _ action: Action, _ delta: Int = 0, enabled: Bool = true) {
            let item = commands.addItem(withTitle: title, action: #selector(performTableAction(_:)), keyEquivalent: "")
            item.target = self
            item.tag = Int(action.rawValue)
            item.representedObject = delta
            item.isEnabled = enabled
        }
        add("在上方插入行", .insertAbove, enabled: active.row > 0)
        add("在下方插入行", .insertBelow)
        add("上移行", .moveRow, -1, enabled: active.row > 1)
        add("下移行", .moveRow, 1, enabled: active.row > 0 && active.row + 1 < model.rows.count)
        add(span == nil ? "删除行" : "删除第 \(active.row + 1) 行", .deleteRow, enabled: model.rows.count > 1)
        commands.addItem(.separator())
        add("在左侧插入列", .insertLeft)
        add("在右侧插入列", .insertRight)
        add("左移列", .moveColumn, -1, enabled: active.column > 0)
        add("右移列", .moveColumn, 1, enabled: active.column + 1 < model.columns.count)
        add(span == nil ? "删除列" : "删除第 \(active.column + 1) 列", .deleteColumn, enabled: model.columns.count > 1)
        commands.addItem(.separator())
        add("左对齐", .alignLeft)
        add("居中对齐", .alignCenter)
        add("右对齐", .alignRight)
        add("默认对齐", .alignDefault)
        commands.addItem(.separator())
        add("调整表格大小…", .resize)
        commands.addItem(withTitle: "剪切表格", action: #selector(cutSource), keyEquivalent: "").target = self
        commands.addItem(withTitle: "复制表格", action: #selector(copySource), keyEquivalent: "").target = self
        add("格式化表格源码", .format)
        add("删除表格", .deleteTable)
        return commands
    }

    @objc private func performTableAction(_ sender: NSMenuItem) {
        guard let action = Action(rawValue: Int32(sender.tag)) else { return }
        if action == .resize { chooseSize(); return }
        change(action, delta: sender.representedObject as? Int ?? 0)
    }

    private var choosingSize = false

    private func chooseSize() {
        guard let window, let address = active, !input.isComposing, !choosingSize,
              case let .native(editor) = editingMode else { return }
        stageInput()
        guard let previous = model, retryDrafts.isEmpty else { return }
        choosingSize = true
        MarkdownTableSize.choose(in: window, rows: previous.rows.count, columns: previous.columns.count) { [weak self] size in
            guard let self else { return }
            self.choosingSize = false
            guard let window = self.window, self.active == address, let current = self.model,
                  current.start == previous.start, current.source.utf16.elementsEqual(previous.source.utf16) else { return }
            window.makeFirstResponder(self.input)
            guard let size, size.rows != current.rows.count || size.columns != current.columns.count else { return }
            guard let next = editor.restructure(current.source, action: .resize, row: address.row,
                                                column: address.column, target: size.rows, width: size.columns) else {
                self.onError?("无法安全调整表格，请检查源码中的分隔符。")
                return
            }
            self.install(next, previous: current, moving: false, firstColumn: false)
        }
    }

    private func navigate(_ step: Int) {
        guard let active, let model, !model.columns.isEmpty else { return }
        let columns = model.columns.count
        let next = active.row * columns + active.column + step
        if (0..<(model.rows.count * columns)).contains(next) {
            _ = activate(Address(row: next / columns, column: next % columns), selectAll: true)
        } else {
            change(.insertBelow, firstColumn: true)
        }
    }

    private func deactivate(returning: Bool, before: Bool = false) {
        guard active != nil else { return }
        if input.hasMarkedText() { input.unmarkText() }
        stageInput()
        clearSpan(redraw: false)
        active = nil
        reservedHeight = 0
        input.removeFromSuperview()
        render()
        // The exit key returns focus immediately. A queued edit only changes the document text.
        if returning, let model { onReturn?(before ? model.start : NSMaxRange(model.range), before) }
    }

    private func setInput(_ value: String, preservingSelection: Bool) {
        updatingInput = true
        let previous = input.selectedRange()
        input.string = value
        if let storage = input.textStorage { AIReadingEmoji.styleEditor(storage) }
        if preservingSelection {
            let length = value.utf16.count
            let start = min(previous.location, length)
            input.setSelectedRange(NSRange(location: start, length: min(previous.length, length - start)))
        }
        updatingInput = false
    }

    func textDidChange(_ notification: Notification) {
        guard !updatingInput, active != nil else { return }
        AIReadingEmoji.refreshEditor(input)
        if positionInput() { render() }
        stageInput()
    }

    func textDidEndEditing(_ notification: Notification) {
        guard !updatingInput else { return }
        Task { [weak self] in
            guard let self, !choosingSize, input.window?.firstResponder !== input else { return }
            deactivate(returning: false)
        }
    }

    private func draft(at address: Address) -> String? {
        edits.draft(in: self, at: address)
    }

    private func stageInput() {
        guard let active, let existing = cell(at: active), !updatingInput, !input.isComposing else { return }
        let value = input.sourceText.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        guard !value.utf16.elementsEqual((draft(at: active) ?? existing.text).utf16) else {
            if draft(at: active) == nil { refreshBreaks(existing) }
            return
        }
        let selection = captureSourceSelection?()
        switch editingMode {
        case let .native(editor):
            guard let previous = model else { return }
            do {
                guard let patch = try editor.editCell(previous, row: active.row, column: active.column,
                                                     input: value, previous: existing.text) else { return }
                let source = (previous.source as NSString).replacingCharacters(in: patch.edit.range, with: patch.edit.text)
                try applyReplacement(active, previous: previous, source: source, range: patch.edit.range,
                                     replacement: patch.edit.text, cell: patch.cell, selection: selection)
            } catch {
                preserveDraft(value, at: active, error: error)
            }
        case .bridge:
            edits.enqueue(.edit(active, value, selection), in: self)
        case .unavailable:
            return
        }
    }

    fileprivate func apply(_ address: Address, value: String, selection: MarkdownTableSelection?) async {
        guard let previous = model, let original = cell(at: address), !value.utf16.elementsEqual(original.text.utf16) else { return }
        do {
            var request = BridgeRequest("markdownTableCell")
            request.text = previous.source
            request.tableRow = address.row
            request.tableColumn = address.column
            request.tableValue = value
            let result: CellResult = try await Bridge.required(request)
            guard !Task.isCancelled else { return }
            guard let current = model, current.source.utf16.elementsEqual(previous.source.utf16) else {
                throw BridgeError(message: "源文档已改变，请在当前表格中重新编辑。")
            }
            guard !result.source.utf16.elementsEqual(previous.source.utf16) else { return }
            let patch = NSRange(location: result.edit.start, length: result.edit.length)
            let cell: MarkdownEditorLayout.Table.Cell
            if let converted = result.liveCell {
                cell = converted
            } else if result.cells.indices.contains(address.row), result.cells[address.row].indices.contains(address.column) {
                let text = result.cells[address.row][address.column]
                cell = .init(text: text, markdown: text, inlines: [])
            } else {
                return
            }
            try applyReplacement(address, previous: current, source: result.source, range: patch,
                                 replacement: result.edit.text, cell: cell, selection: selection)
        } catch {
            guard !Task.isCancelled else { return }
            preserveDraft(value, at: address, error: error)
        }
    }

    private func applyReplacement(_ address: Address, previous: MarkdownEditorLayout.Table, source: String,
                                  range: NSRange, replacement: String, cell: MarkdownEditorLayout.Table.Cell,
                                  selection: MarkdownTableSelection?) throws {
        var rows = previous.rows
        rows[address.row][address.column] = cell
        model = .init(start: previous.start, source: source, columns: previous.columns, rows: rows)
        guard onApplyEdit?(previous.start, previous.source, range, replacement, source, selection) == true else {
            model = previous
            throw BridgeError(message: "源文档已改变，单元格输入可重新打开继续。")
        }
        retryDrafts[address] = nil
        if active == address { refreshBreaks(cell) }
        // The live field occupies this cell until Tab, Enter, or Escape redraws it.
        if active == address, case .native = editingMode { return }
        render()
    }

    private func refreshBreaks(_ cell: MarkdownEditorLayout.Table.Cell) {
        guard !input.isComposing, cell.expandedText != nil || input.string.contains("\n"),
              !input.string.utf16.elementsEqual(cell.editingText.utf16),
              input.sourceText.utf16.elementsEqual(cell.text.utf16) else { return }
        let selection = input.selectedRange()
        let old = input.string as NSString
        func project(_ index: Int) -> Int {
            var remaining = old.substring(to: index).replacingOccurrences(of: "\n", with: "").utf16.count
            var offset = 0
            for unit in cell.editingText.utf16 {
                if unit != 10 {
                    if remaining == 0 { break }
                    remaining -= 1
                }
                offset += 1
            }
            return offset
        }
        let start = project(selection.location)
        let end = project(NSMaxRange(selection))
        setInput(cell.editingText, preservingSelection: false)
        input.setSelectedRange(NSRange(location: start, length: end - start))
        if positionInput() { render() }
    }

    private func preserveDraft(_ value: String, at address: Address, error: Error) {
        retryDrafts[address] = value
        onError?(error.localizedDescription)
    }

    private func render() {
        guard let model, availableWidth > 0 else { return }
        let minimum = sourceFont.pointSize * 6 + 18
        let cellWidth = max(minimum - 18, availableWidth / CGFloat(max(1, model.columns.count)) - 18)
        // The active input can grow a row without contributing its width to the table.
        for _ in 0..<2 {
            let text = NSMutableAttributedString()
            var widths = Array(repeating: minimum, count: model.columns.count)
            var newRanges: [[NSRange]] = []
            var specs: [AIMathSpec] = []
            hasMedia = false
            for (row, cells) in model.rows.enumerated() {
                var line: [NSRange] = []
                for (column, cell) in cells.enumerated() {
                    let start = text.length
                    let attributes = cellAttributes(header: row == 0)
                    if active == Address(row: row, column: column) {
                        if table.markdownMinimums.indices.contains(column) {
                            widths[column] = max(widths[column], table.markdownMinimums[column])
                        }
                        if reservedHeight > 0 {
                            let spacer = NSTextAttachment()
                            spacer.image = NSImage(size: NSSize(width: 1, height: reservedHeight))
                            spacer.bounds = NSRect(x: 0, y: 0, width: 0.01, height: reservedHeight)
                            text.append(NSAttributedString(attachment: spacer))
                        }
                    } else if span?.endCell == Address(row: row, column: column) {
                        text.append(NSAttributedString(string: cell.editingText.replacingOccurrences(of: "\n", with: "\u{2028}"),
                                                       attributes: attributes))
                    } else {
                        text.append(renderCell(cell, attributes: attributes, width: cellWidth, minimum: &widths[column], specs: &specs))
                    }
                    text.append(NSAttributedString(string: "\n", attributes: attributes))
                    let range = NSRange(location: start, length: text.length - start)
                    line.append(range)
                    let address = Address(row: row, column: column)
                    if let active, let span, index(address) > min(index(active), index(span.endCell)),
                       index(address) < max(index(active), index(span.endCell)) {
                        text.addAttribute(.backgroundColor, value: NSColor.selectedTextBackgroundColor, range: range)
                    }
                    if let dragDestination, case .reorder(_, let columnDrag, _) = gesture,
                       columnDrag ? column == dragDestination.column : row == dragDestination.row {
                        text.addAttribute(.backgroundColor, value: NSColor.selectedTextBackgroundColor, range: range)
                    }
                }
                newRanges.append(line)
            }
            ranges = newRanges
            let cells = ranges.map { row in
                row.enumerated().map { column, range in
                    AIReadingTable.Cell(range: range, alignment: model.columns[column])
                }
            }
            table.markdownMinimums = widths
            table.install(content: text, rows: cells, originalSource: model.source, viewportWidth: availableWidth, palette: palette)
            math.request(specs)
            if !positionInput() { break }
        }
        if span != nil { highlight() }
        placeLayout(remeasure: false)
    }

    private func placeLayout(remeasure: Bool = true) {
        let next = table.preferredHeight
        table.place(in: NSRect(x: 0, y: 0, width: availableWidth, height: bounds.height > 0 ? bounds.height : next))
        // Follow the first typeset header line, including TextKit's cell padding and baseline.
        if margin.marker != nil, let header = ranges.first, let manager = surface.layoutManager,
           let index = header.indices.first(where: { active != Address(row: 0, column: $0) && header[$0].length > 1 }) {
            let glyph = manager.glyphIndexForCharacter(at: header[index].location)
            let line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let baseline = surface.textContainerOrigin.y + line.minY + manager.location(forGlyphAt: glyph).y
            markerTop = baseline - manager.defaultBaselineOffset(for: sourceFont)
        }
        if remeasure && positionInput() { render(); return }
        if abs(next - preferredHeight) > 0.5 {
            preferredHeight = next
            invalidateIntrinsicContentSize()
            guard !pendingSizeNotification else { return }
            pendingSizeNotification = true
            Task { [weak self] in
                guard let self else { return }
                pendingSizeNotification = false
                onSizeChanged?()
            }
        }
    }

    private func positionInput() -> Bool {
        guard let active, let area = rect(for: active),
              let manager = input.layoutManager, let container = input.textContainer else { return false }
        let frame = area.insetBy(dx: 1, dy: 1)
        if input.frame != frame { input.frame = frame }
        manager.ensureLayout(for: container)
        let height = ceil(max(manager.usedRect(for: container).height, manager.extraLineFragmentUsedRect.maxY))
        let next = height > 23 ? height - 3 : 0
        guard abs(reservedHeight - next) > 0.5 else { return false }
        reservedHeight = next
        return true
    }

    private func cellAttributes(header: Bool) -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = 23
        return [.font: header ? NSFont.systemFont(ofSize: sourceFont.pointSize, weight: .semibold) : sourceFont,
                .foregroundColor: palette.ink, .paragraphStyle: style]
    }

    private func renderCell(_ cell: MarkdownEditorLayout.Table.Cell, attributes: [NSAttributedString.Key: Any], width: CGFloat,
                            minimum: inout CGFloat, specs: inout [AIMathSpec]) -> NSAttributedString {
        guard !cell.inlines.isEmpty else { return NSAttributedString(string: cell.text, attributes: attributes) }
        let result = NSMutableAttributedString(string: cell.markdown, attributes: attributes)
        let valid = cell.inlines.filter { $0.length > 0 && $0.start >= 0 && NSMaxRange($0.range) <= result.length }
        for inline in valid where !inline.isReplacement {
            switch inline.kind {
            case .bold, .italic:
                result.enumerateAttribute(.font, in: inline.range) { value, range, _ in
                    let font = value as? NSFont ?? self.sourceFont
                    let trait: NSFontTraitMask = inline.kind == .bold ? .boldFontMask : .italicFontMask
                    result.addAttribute(.font, value: NSFontManager.shared.convert(font, toHaveTrait: trait), range: range)
                }
            case .underline: result.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: inline.range)
            case .strike: result.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: inline.range)
            case .code:
                result.addAttributes([.font: NSFont.monospacedSystemFont(ofSize: sourceFont.pointSize, weight: .regular),
                                      .backgroundColor: palette.panel], range: inline.range)
            case .link:
                result.addAttributes([.foregroundColor: NSColor.linkColor,
                                      .underlineStyle: NSUnderlineStyle.single.rawValue], range: inline.range)
            default: break
            }
        }
        var candidates = valid.filter(\.isReplacement)
        if cell.markdown.contains("\\|") {
            // Table escapes also apply inside code spans. Record them in source coordinates
            // before Markdown replacements change backslash parity in the displayed text.
            let pipe: Unicode.Scalar = "|"
            let backslash: Unicode.Scalar = "\\"
            var slashes = 0
            for (offset, character) in cell.markdown.utf16.enumerated() {
                if character == pipe.value, slashes % 2 != 0 {
                    candidates.append(.init(start: offset - 1, length: 1, kind: .hidden, value: nil,
                                            revealStart: -1, revealLength: 0))
                }
                slashes = character == backslash.value ? slashes + 1 : 0
            }
        }
        var replacements: [MarkdownEditorLayout.Inline] = []
        for inline in candidates.sorted(by: {
            if $0.start == $1.start { return $0.length > $1.length }
            return $0.start < $1.start
        }) where replacements.last.map({ NSIntersectionRange($0.range, inline.range).length == 0 }) ?? true {
            replacements.append(inline)
        }
        for inline in replacements.reversed() {
            let attachment: NSTextAttachment?
            switch (inline.kind, inline.value) {
            case (.cellBreak, _):
                let symbol = NSMutableAttributedString(string: "↵\u{2028}", attributes: attributes)
                symbol.addAttributes([.font: NSFont.systemFont(ofSize: sourceFont.pointSize * 0.8),
                                      .foregroundColor: NSColor.secondaryLabelColor], range: NSRange(location: 0, length: 1))
                result.replaceCharacters(in: inline.range, with: symbol)
                continue
            case (.math, let source?):
                let spec = AIMathSpec(source: source, display: false)
                specs.append(spec)
                hasMedia = true
                attachment = math.attachment(spec, color: palette.ink, maximumWidth: .greatestFiniteMagnitude, fontSize: sourceFont.pointSize)
                if let attachment { minimum = max(minimum, ceil(attachment.bounds.width) + 18) }
            case (.image, let source?):
                hasMedia = true
                if let image = loadImage?(source), image.size.width > 0, image.size.height > 0 {
                    let ratio = min(1, width / image.size.width)
                    let preview = NSTextAttachment()
                    preview.image = image
                    preview.bounds = NSRect(x: 0, y: 0, width: image.size.width * ratio, height: image.size.height * ratio)
                    attachment = preview
                } else {
                    attachment = nil
                }
            default:
                attachment = nil
            }
            if let attachment {
                let replacement = NSMutableAttributedString(attributedString: NSAttributedString(attachment: attachment))
                replacement.addAttributes(attributes, range: NSRange(location: 0, length: replacement.length))
                result.replaceCharacters(in: inline.range, with: replacement)
            } else {
                let replacement: String
                switch inline.kind {
                case .hidden:
                    replacement = ""
                case .image:
                    let original = (cell.markdown as NSString).substring(with: inline.range)
                    let alt = original.range(of: "](").map { String(original.dropFirst(2)[..<$0.lowerBound]) }
                    replacement = "[图片] " + (alt ?? "")
                default:
                    replacement = inline.value ?? ""
                }
                result.replaceCharacters(in: inline.range, with: replacement)
            }
        }
        AIReadingEmoji.styleEditor(result)
        return result
    }

    private func alignment(_ value: String?) -> NSTextAlignment {
        switch value {
        case "center": .center
        case "right": .right
        default: .left
        }
    }
}

/// Sequences table input and history in the order received by one source document.
@MainActor
final class MarkdownTableEditQueue {
    private struct Entry {
        weak var table: MarkdownNativeTable?
        let operation: MarkdownNativeTable.Operation

        var canRun: Bool {
            if case .undo = operation { return true }
            return table != nil
        }

        func draft(in owner: MarkdownNativeTable, at address: MarkdownNativeTable.Address) -> String? {
            guard table === owner, case let .edit(target, value, _) = operation, target == address else { return nil }
            return value
        }
    }

    private var pending: [Entry] = []
    private var current: Entry?
    private var task: Task<Void, Never>?
    private var waiters: [CheckedContinuation<Void, Never>] = []
    var onHistory: ((Bool) async -> Void)?

    var hasPendingEdit: Bool { current != nil || !pending.isEmpty }
    var redoAvailability: Bool? {
        switch pending.last?.operation ?? current?.operation {
        case .edit: false
        case .undo(false): true
        default: nil
        }
    }

    fileprivate func enqueue(_ operation: MarkdownNativeTable.Operation, in table: MarkdownNativeTable) {
        pending.append(Entry(table: table, operation: operation))
        runNext()
    }

    func enqueueHistory(redo: Bool) {
        pending.append(Entry(table: nil, operation: .undo(redo)))
        runNext()
    }

    fileprivate func draft(in table: MarkdownNativeTable, at address: MarkdownNativeTable.Address) -> String? {
        for item in pending.reversed() {
            if let value = item.draft(in: table, at: address) { return value }
        }
        return current?.draft(in: table, at: address)
    }

    fileprivate func remove(_ table: MarkdownNativeTable) {
        pending.removeAll { !$0.canRun || $0.table === table }
        if current?.table === table { task?.cancel() }
        runNext()
    }

    func cancelAll() {
        pending.removeAll()
        task?.cancel()
        runNext()
    }

    func flush() async {
        guard hasPendingEdit else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func runNext() {
        guard current == nil else { return }
        pending.removeAll { !$0.canRun }
        guard !pending.isEmpty else {
            let finished = waiters
            waiters.removeAll()
            for waiter in finished { waiter.resume() }
            return
        }
        let entry = pending.removeFirst()
        current = entry
        task = Task { [weak self] in
            if !Task.isCancelled {
                switch entry.operation {
                case let .edit(address, value, selection):
                    await entry.table?.apply(address, value: value, selection: selection)
                case let .undo(redo):
                    await self?.onHistory?(redo)
                }
            }
            guard let self else { return }
            current = nil
            task = nil
            runNext()
        }
    }
}

@MainActor
private final class MarkdownTableSurface: NSTextView {
    weak var owner: MarkdownNativeTable?
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 1, event.modifierFlags.intersection([.control, .command, .option]).isEmpty,
           owner?.beginMouse(event) == true { return }
        owner?.clearSpan()
        super.mouseDown(with: event)
    }
    override func mouseDragged(with event: NSEvent) {
        if owner?.followMouse(event, finished: false) != true { super.mouseDragged(with: event) }
    }
    override func mouseUp(with event: NSEvent) {
        if owner?.followMouse(event, finished: true) != true { super.mouseUp(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? { nil }
}

@MainActor
private final class MarkdownNativeCellInput: CurrencyTextView {
    override var markdownInput: Bool { true }
    override var completesMath: Bool { true }
    weak var owner: MarkdownNativeTable?
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 1, event.modifierFlags.intersection([.control, .command, .option]).isEmpty,
           owner?.beginMouse(event) == true { return }
        owner?.clearSpan()
        super.mouseDown(with: event)
    }
    override func mouseDragged(with event: NSEvent) {
        if owner?.followMouse(event, finished: false) != true { super.mouseDragged(with: event) }
    }
    override func mouseUp(with event: NSEvent) {
        if owner?.followMouse(event, finished: true) != true { super.mouseUp(with: event) }
    }

    var tableMenu: (() -> NSMenu?)?
    var arrow: ((UInt16, Bool) -> Void)?
    var structure: ((MarkdownCellEditor.Action, Int) -> Void)?
    var navigate: ((Int) -> Void)?
    var leave: (() -> Void)?
    var undoSource: ((Bool) -> Void)?
    var committedInput: (() -> Void)?
    private var confirmingComposition = false
    private var inserting = false
    var isComposing: Bool { hasMarkedText() || confirmingComposition || inserting }

    var sourceText: String {
        string.contains("\n") ? string.replacingOccurrences(of: "\n", with: "") : string
    }

    private static let trailingBreak = #"(?i)<br[ \t]*/?>\z"#

    private func removeBreak(backwards: Bool) -> Bool {
        let caret = selectedRange()
        let boundary = caret.location - (backwards ? 1 : 0)
        let text = string as NSString
        guard caret.length == 0, boundary >= 0, boundary < text.length, text.character(at: boundary) == 10,
              let tag = text.substring(to: boundary).range(of: Self.trailingBreak, options: .regularExpression)
        else { return false }
        let length = NSRange(tag, in: text.substring(to: boundary)).length
        insertText("", replacementRange: NSRange(location: boundary - length, length: length + 1))
        return true
    }

    override func selectAll(_ sender: Any?) {
        owner?.selectEndpoint()
        super.selectAll(sender)
    }

    override func writeSelection(to board: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard owner?.hasSpan == true else { return super.writeSelection(to: board, types: types) }
        return owner?.copyCells(to: board) == true
    }

    override func readSelection(from board: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        if owner?.pasteCells(from: board) == true { return true }
        if let text = board.string(forType: .string) {
            insertLiteral(text, replacementRange: selectedRange())
            return true
        }
        return super.readSelection(from: board, type: type)
    }

    override func copy(_ sender: Any?) {
        guard owner?.hasSpan == true else { super.copy(sender); return }
        _ = owner?.copyCells(to: .general)
    }

    override func cut(_ sender: Any?) {
        guard owner?.hasSpan == true else { super.cut(sender); return }
        if owner?.copyCells(to: .general) == true { _ = owner?.selected(.replace) }
    }

    override func paste(_ sender: Any?) {
        let board = NSPasteboard.general
        if owner?.pasteCells(from: board) == true { return }
        guard let text = board.string(forType: .string) else { super.paste(sender); return }
        insertLiteral(text, replacementRange: selectedRange())
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if owner?.hasSpan == true, item.action == #selector(copy(_:)) || item.action == #selector(cut(_:)) { return true }
        return super.validateUserInterfaceItem(item)
    }

    override func setMarkedText(_ value: Any, selectedRange: NSRange, replacementRange: NSRange) {
        guard !confirmingComposition, owner?.hasSpan == true else {
            super.setMarkedText(value, selectedRange: selectedRange, replacementRange: replacementRange)
            return
        }
        if !hasMarkedText() { owner?.captureCompositionOffset() }
        confirmingComposition = true
        defer { confirmingComposition = false }
        super.setMarkedText(value, selectedRange: selectedRange, replacementRange: replacementRange)
        if !hasMarkedText() { owner?.restoreCompositionAnchor() }
    }

    override func insertCommitted(_ value: Any, replacementRange: NSRange) {
        // NSTextView may reenter both text methods while unmarking the candidate.
        if confirmingComposition {
            super.insertCommitted(value, replacementRange: replacementRange)
            return
        }
        if owner?.hasSpan == true, let text = (value as? String) ?? (value as? NSAttributedString)?.string {
            if hasMarkedText() {
                confirmingComposition = true
                super.unmarkText()
                owner?.restoreCompositionAnchor()
                confirmingComposition = false
                if text.isEmpty { return }
            }
            _ = owner?.selected(.replace, value: text)
            return
        }
        // AppKit finishes updating its selection and spelling ranges after textDidChange.
        // Apply the projected line breaks only once that insertion has returned.
        let nested = inserting
        inserting = true
        defer {
            inserting = nested
            if !isComposing { committedInput?() }
        }
        if let text = (value as? String) ?? (value as? NSAttributedString)?.string,
           text.contains("\n") || text.contains("\r") || text.contains("\r\n") {
            let rows = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
                .components(separatedBy: "\n")
            var result = ""
            for (index, row) in rows.enumerated() {
                result += row
                if index + 1 < rows.count {
                    if row.range(of: Self.trailingBreak, options: .regularExpression) == nil { result += "<br />" }
                    result += "\n"
                }
            }
            super.insertCommitted(result, replacementRange: replacementRange)
            return
        }
        super.insertCommitted(value, replacementRange: replacementRange)
    }

    override func unmarkText() {
        if hasMarkedText(), !confirmingComposition {
            let pending = owner?.hasSpan == true ? (string as NSString).substring(with: markedRange()) : nil
            confirmingComposition = true
            super.unmarkText()
            if pending != nil { owner?.restoreCompositionAnchor() }
            confirmingComposition = false
            if let pending {
                if !pending.isEmpty { _ = owner?.selected(.replace, value: CurrencyInput.converted(pending) ?? pending) }
            } else if !hasMarkedText() { committedInput?() }
        } else {
            super.unmarkText()
        }
    }

    private func atEdge(_ key: UInt16, control: Bool) -> Bool {
        let caret = selectedRange()
        guard caret.length == 0 else { return false }
        let count = string.utf16.count
        if key == 123 { return caret.location == 0 }
        if key == 124 { return caret.location == count }
        return control || onBoundaryLine(caret.location, up: key == 126)
    }

    func onBoundaryLine(_ offset: Int, up: Bool) -> Bool {
        let count = string.utf16.count
        if count == 0 { return true }
        guard let manager = layoutManager, let container = textContainer else { return false }
        manager.ensureLayout(for: container)
        // A trailing hard break has a separate, glyphless final line.
        if offset == count && manager.extraLineFragmentTextContainer != nil { return !up }
        let glyph = manager.glyphIndexForCharacter(at: min(count - 1, offset))
        var line = NSRange()
        _ = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &line)
        if up { return line.location == 0 }
        return NSMaxRange(line) == manager.numberOfGlyphs && manager.extraLineFragmentTextContainer == nil
    }

    private func handleFormat(_ event: NSEvent) -> Bool {
        guard window?.firstResponder === self, !isComposing, let owner,
              let action = MarkdownCellEditor.RangeOperation.emphasis(event) else { return false }
        owner.toggleEmphasis(action)
        return true
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, !hasMarkedText(), owner?.escapeMarking() == true { return }
        if handleFormat(event) { return }
        if !hasMarkedText() {
            if owner?.rangeKey(event) == true { return }
            let modifiers = event.modifierFlags.intersection([.control, .command, .option, .shift])
            switch event.keyCode {
            case 123...126:
                if modifiers == .option {
                    structure?(event.keyCode < 125 ? .moveColumn : .moveRow,
                               event.keyCode == 123 || event.keyCode == 126 ? -1 : 1)
                    return
                }
                if (modifiers.isEmpty || modifiers == .control), atEdge(event.keyCode, control: modifiers == .control) {
                    arrow?(event.keyCode, modifiers == .control)
                    return
                }
            case 0 where modifiers == .control:
                selectAll(nil)
                return
            case 48 where modifiers.isEmpty || modifiers == .shift:
                navigate?(modifiers == .shift ? -1 : 1)
                return
            case 51, 117:
                if event.keyCode == 51 && modifiers == [.control, .shift] {
                    structure?(.deleteRow, 0)
                    return
                }
                if modifiers.isEmpty && removeBreak(backwards: event.keyCode == 51) { return }
            case 36, 53, 76:
                if modifiers == .control && event.keyCode != 53 {
                    structure?(.insertBelow, 0)
                    return
                }
                if modifiers == .shift && event.keyCode != 53 {
                    insertText("\n", replacementRange: selectedRange())
                    return
                }
                if modifiers.isEmpty { leave?(); return }
            default: break
            }
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if handleFormat(event) { return true }
        let modifiers = event.modifierFlags.intersection([.control, .command, .option, .shift])
        if modifiers.contains(.command) || modifiers.contains(.control) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "a" where modifiers == .control:
                selectAll(nil)
                return true
            case "z":
                undoSource?(modifiers.contains(.shift))
                return true
            case "y" where modifiers.contains(.control):
                undoSource?(true)
                return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? { tableMenu?() ?? TeXeedTextContextMenu.editing(self) }
}
