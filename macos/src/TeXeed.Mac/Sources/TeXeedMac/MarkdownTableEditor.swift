import AppKit
import WebKit

struct MarkdownTable: Decodable {
    let id: String
    var start: Int
    var source: String
    var cells: [[String]]
    let kind: String
}

private struct MarkdownCellEdit: Decodable {
    struct Replacement: Decodable { let start: Int; let length: Int; let text: String }
    let edit: Replacement
    let source: String
    let cells: [[String]]
    let html: String
    let formulas: [MarkdownFormula]
}

@MainActor final class MarkdownTableEditor: NSObject, WKScriptMessageHandler, NSTextViewDelegate {
    private struct Address: Equatable { let table: String; let row: Int; let column: Int }
    private enum Transition {
        case close(returnToSource: Bool)
        case move(Address)
        case clicked(Address, CGRect)
        case undo(redo: Bool)
    }

    private weak var web: WKWebView?
    private weak var overlay: NSView?
    private weak var source: SourceEditor?
    private let cell = MarkdownCellTextView()
    private var tables: [String: MarkdownTable] = [:]
    private var active: Address?
    private var placing: Address?
    private var pending: String?
    private var transition: Transition?
    private var editTask: Task<Void, Never>?
    private var isUpdating = false
    private var needsRefresh = false
    private var contextSelection: String?
    var onError: ((String) -> Void)?
    var onRefresh: (() -> Void)?
    var isEditing: Bool { active != nil }
    var hasPendingEdit: Bool { editTask != nil }

    init(web: WKWebView, overlay: NSView, source: SourceEditor) {
        self.web = web
        self.overlay = overlay
        self.source = source
        super.init()
        cell.delegate = self
        cell.isRichText = false
        cell.allowsUndo = false
        cell.isHorizontallyResizable = false
        cell.isVerticallyResizable = false
        cell.textContainer?.widthTracksTextView = true
        cell.textContainerInset = NSSize(width: 5, height: 3)
        cell.drawsBackground = true
        cell.backgroundColor = .textBackgroundColor
        cell.textColor = .textColor
        cell.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        cell.wantsLayer = true
        cell.layer?.borderWidth = 1
        cell.layer?.borderColor = NSColor.controlAccentColor.cgColor
        cell.isAutomaticQuoteSubstitutionEnabled = false
        cell.isAutomaticDashSubstitutionEnabled = false
        cell.navigate = { [weak self] step in self?.navigate(step) }
        cell.leave = { [weak self] in self?.request(.close(returnToSource: true)) }
        cell.undoSource = { [weak self] redo in self?.request(.undo(redo: redo)) }
        let controller = web.configuration.userContentController
        controller.add(self, contentWorld: .defaultClient, name: "texeedMarkdownTable")
        controller.addUserScript(WKUserScript(source: Self.script, injectionTime: .atDocumentEnd,
                                              forMainFrameOnly: true, in: .defaultClient))
    }

    func load(_ entries: [MarkdownTable]) {
        editTask?.cancel()
        editTask = nil
        pending = nil
        transition = nil
        active = nil
        placing = nil
        needsRefresh = false
        cell.removeFromSuperview()
        tables = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
    }

    func dismiss() {
        if active != nil { request(.close(returnToSource: false)) }
    }

    func flush() async { await editTask?.value }

    func textDidChange(_ notification: Notification) {
        guard !isUpdating, active != nil, !cell.hasMarkedText() else { return }
        pending = cell.string
        runQueue()
    }

    func textDidEndEditing(_ notification: Notification) {
        guard active != nil, !isUpdating else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            guard let self, active != nil, transition == nil, cell.window?.firstResponder !== cell else { return }
            request(.close(returnToSource: false))
        }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any], let kind = body["kind"] as? String else { return }
        if kind == "contextSelection" { showCopyMenu(body); return }
        guard let table = body["table"] as? String,
              let row = body["row"] as? Int, let column = body["column"] as? Int,
              let rect = coordinates(body), cells(Address(table: table, row: row, column: column)) != nil else { return }
        let address = Address(table: table, row: row, column: column)
        if kind == "click" { request(.clicked(address, rect)) }
        else if kind == "place" {
            if placing == address { activate(address, rect: rect) }
            else if active == address { position(rect) }
        }
    }

    private func activate(_ address: Address, rect: CGRect) {
        guard let overlay, let web, let value = cells(address) else { return }
        placing = nil
        active = address
        isUpdating = true
        cell.string = value
        if cell.superview == nil { overlay.addSubview(cell, positioned: .above, relativeTo: web) }
        position(rect)
        overlay.window?.makeFirstResponder(cell)
        cell.setSelectedRange(NSRange(location: 0, length: (value as NSString).length))
        isUpdating = false
    }

    private func navigate(_ step: Int) {
        guard let active, let table = tables[active.table], let width = table.cells.first?.count, width > 0 else { return }
        let next = active.row * width + active.column + step
        if (0..<(table.cells.count * width)).contains(next) {
            request(.move(Address(table: active.table, row: next / width, column: next % width)))
        } else { request(.close(returnToSource: true)) }
    }

    private func request(_ next: Transition) {
        if editTask == nil { perform(next) }
        else { transition = next }
    }

    private func perform(_ next: Transition) {
        let old = active
        active = nil
        placing = nil
        switch next {
        case let .clicked(address, rect): activate(address, rect: rect)
        case let .move(address):
            placing = address
            invoke("return window.texeedMarkdownCell?.focus(table, row, column)", address: address)
        case let .close(returning):
            cell.removeFromSuperview()
            invoke("return window.texeedMarkdownCell?.clear()")
            if returning, let old, let table = tables[old.table] {
                source?.returnFromMarkdownTable(after: table.start + table.source.utf16.count)
            }
            if needsRefresh { onRefresh?() }
            needsRefresh = false
        case let .undo(redo):
            cell.removeFromSuperview()
            invoke("return window.texeedMarkdownCell?.clear()")
            source?.undoMarkdownTableEdit(redo: redo)
            onRefresh?()
        }
    }

    private func runQueue() {
        guard editTask == nil else { return }
        editTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while let value = pending, let active, let table = tables[active.table], !Task.isCancelled {
                pending = nil
                do {
                    var request = BridgeRequest("markdownTableCell")
                    request.text = table.source
                    request.tableRow = active.row
                    request.tableColumn = active.column
                    request.tableValue = value
                    request.tableKind = table.kind
                    let result: MarkdownCellEdit = try await Bridge.required(request)
                    try Task.checkCancellation()
                    try apply(result, to: table, at: active)
                } catch is CancellationError { return }
                catch {
                    self.pending = nil
                    isUpdating = true
                    cell.string = cells(active) ?? table.cells[active.row][active.column]
                    isUpdating = false
                    onError?(error.localizedDescription)
                }
            }
            guard !Task.isCancelled else { return }
            editTask = nil
            if let next = transition {
                transition = nil
                perform(next)
            }
        }
    }

    private func apply(_ result: MarkdownCellEdit, to old: MarkdownTable, at address: Address) throws {
        if result.source == old.source { return }
        let tableRange = NSRange(location: old.start, length: old.source.utf16.count)
        let range = NSRange(location: old.start + result.edit.start, length: result.edit.length)
        guard active == address, source?.replaceMarkdownRange(tableRange: tableRange, expectedTable: old.source,
                                                              range: range, replacement: result.edit.text) == true else {
            throw BridgeError(message: "此处的 Markdown 已改变，请重新打开编辑区域。")
        }
        let movement = result.source.utf16.count - old.source.utf16.count
        tables[old.id] = MarkdownTable(id: old.id, start: old.start, source: result.source, cells: result.cells, kind: old.kind)
        if old.kind != "table" { needsRefresh = true }
        if movement != 0 {
            for id in Array(tables.keys) where (tables[id]?.start ?? 0) > old.start { tables[id]?.start += movement }
        }
        let html = MathRenderer.render(result.html, formulas: result.formulas)
        invoke("return window.texeedMarkdownCell?.update(table, row, column, html)", address: address, html: html)
    }

    private func cells(_ address: Address) -> String? {
        guard let model = tables[address.table], model.cells.indices.contains(address.row),
              model.cells[address.row].indices.contains(address.column) else { return nil }
        return model.cells[address.row][address.column]
    }

    private func coordinates(_ body: [String: Any]) -> CGRect? {
        guard let x = body["x"] as? Double, let y = body["y"] as? Double,
              let width = body["width"] as? Double, let height = body["height"] as? Double,
              x.isFinite, y.isFinite, width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private func showCopyMenu(_ message: [String: Any]) {
        guard let web, web.window != nil, !web.isHiddenOrHasHiddenAncestor,
              let text = message["text"] as? String, !text.isEmpty,
              let x = message["x"] as? Double, let y = message["y"] as? Double, x.isFinite, y.isFinite else { return }
        let point = CGPoint(x: x, y: web.isFlipped ? y : web.bounds.height - y)
        guard web.bounds.contains(point) else { return }
        contextSelection = text
        defer { contextSelection = nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for title in ["剪切", "复制", "粘贴"] {
            let item = NSMenuItem(title: title, action: title == "复制" ? #selector(copyFromPreview) : nil, keyEquivalent: "")
            item.target = self
            item.isEnabled = title == "复制"
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: point, in: web)
    }

    @objc private func copyFromPreview() {
        guard let contextSelection else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(contextSelection, forType: .string)
    }

    private func position(_ rect: CGRect) {
        guard let web, let overlay else { return }
        let origin = web.isFlipped ? rect.minY : web.bounds.height - rect.maxY
        let frame = overlay.convert(CGRect(x: rect.minX, y: origin, width: rect.width, height: rect.height), from: web)
        let visible = frame.intersection(overlay.convert(web.bounds, from: web))
        cell.frame = visible.isNull ? .zero : visible
    }

    private func invoke(_ script: String, address: Address? = nil, html: String? = nil) {
        var arguments: [String: Any] = [:]
        if let address { arguments = ["table": address.table, "row": address.row, "column": address.column] }
        if let html { arguments["html"] = html }
        web?.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .defaultClient, completionHandler: nil)
    }

    private static let script = """
    (() => {
      if (window.texeedMarkdownCell) return;
      let active;
      const find = (table, row, column) => Array.from(document.querySelectorAll('[data-texeed-table]')).find(cell =>
        cell.dataset.texeedTable === table && Number(cell.dataset.texeedRow) === row && Number(cell.dataset.texeedColumn) === column);
      const post = (kind, cell) => {
        if (!cell) return;
        const r = cell.getBoundingClientRect();
        window.webkit.messageHandlers.texeedMarkdownTable.postMessage({kind, table: cell.dataset.texeedTable,
          row: Number(cell.dataset.texeedRow), column: Number(cell.dataset.texeedColumn), x: r.x, y: r.y, width: r.width, height: r.height});
      };
      document.addEventListener('click', event => {
        const cell = event.target.closest('[data-texeed-table]');
        if (!cell || event.target.closest('a')) return;
        active = cell;
        post('click', cell);
      });
      document.addEventListener('contextmenu', event => {
        event.preventDefault();
        const selected = window.getSelection();
        if (!selected || selected.isCollapsed || !selected.rangeCount) return;
        const inside = Array.from(selected.getRangeAt(0).getClientRects()).some(rect =>
          event.clientX >= rect.left && event.clientX <= rect.right && event.clientY >= rect.top && event.clientY <= rect.bottom);
        if (inside) window.webkit.messageHandlers.texeedMarkdownTable.postMessage({kind:'contextSelection',
          text:selected.toString(), x:event.clientX, y:event.clientY});
      });
      const reposition = () => post('place', active);
      document.addEventListener('scroll', reposition, true);
      window.addEventListener('resize', reposition);
      window.texeedMarkdownCell = {
        focus(table, row, column) { active = find(table, row, column); active?.scrollIntoView({block:'nearest',inline:'nearest'}); reposition(); },
        update(table, row, column, html) { const cell = find(table, row, column); if (cell) cell.innerHTML = html; reposition(); },
        clear() { active = undefined; }
      };
    })()
    """
}

@MainActor private final class MarkdownCellTextView: CurrencyTextView {
    override var markdownInput: Bool { true }
    override var completesMath: Bool { true }
    var navigate: ((Int) -> Void)?
    var leave: (() -> Void)?
    var undoSource: ((Bool) -> Void)?

    override func menu(for event: NSEvent) -> NSMenu? { TeXeedTextContextMenu.editing(self) }

    override func keyDown(with event: NSEvent) {
        if !hasMarkedText() {
            switch event.keyCode {
            case 48:
                navigate?(event.modifierFlags.contains(.shift) ? -1 : 1)
                return
            case 36, 53, 76:
                leave?()
                return
            default: break
            }
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "z" {
            undoSource?(event.modifierFlags.contains(.shift))
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
