import AppKit
import CoreImage
import PDFKit

struct PDFReadingState: Codable, Equatable {
    let page: Int
    let zoom: Double
    let fitWidth: Bool
    // The viewport center in unrotated PDF page coordinates.
    let x: Double?
    let y: Double?
}

@MainActor
final class PDFPreview: NSView {
    var onInverse: ((Int, Double, Double) -> Void)?
    var onUserScroll: (() -> Void)?
    var pageCount: Int { viewer.document?.pageCount ?? 0 }
    var currentPageNumber: Int? {
        guard let document = viewer.document, let page = viewer.currentPage else { return nil }
        let index = document.index(for: page)
        return (0..<document.pageCount).contains(index) ? index + 1 : nil
    }

    private let viewer = SourcePDFView()
    private let pageField = NSTextField(string: "")
    private let pageCountLabel = NSTextField(labelWithString: "")
    private let zoomLabel = NSTextField(labelWithString: "")
    private let emptyLabel = NSTextField(labelWithString: "等待首次编译")
    private lazy var previousButton = button("chevron.left", title: "上一页", action: #selector(previousPage))
    private lazy var nextButton = button("chevron.right", title: "下一页", action: #selector(nextPage))
    private lazy var zoomOutButton = button("minus", title: "缩小", action: #selector(zoomOut))
    private lazy var zoomInButton = button("plus", title: "放大", action: #selector(zoomIn))
    private lazy var fitButton = button("arrow.left.and.right", title: "适合宽度", action: #selector(fitWidth))
    private var displayedURL: URL?
    private var originalData: Data?
    private var invertPage = false
    private weak var filteredDocumentView: NSView?
    private var autoCrop = false
    private var cropAnalysis: Task<Void, Never>?
    private var cropAnalysisID: UUID?
    private var originalBoxes: [CGRect] = []
    private var detectedBoxes: [CGRect?]?
    private var pageLayouts: [PDFPageLayout] = []
    private var positions: [URL: PDFReadingState] = [:]
    private var pendingReadingState: PDFReadingState?
    private var highlight: (page: PDFPage, annotation: PDFAnnotation)?
    private var highlightTimer: Task<Void, Never>?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    deinit {
        cropAnalysis?.cancel()
        highlightTimer?.cancel()
    }

    func applyAppearance(dark: Bool, invert: Bool, autoCrop: Bool) {
        invertPage = dark && invert
        appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let background: NSColor = dark
            ? NSColor(srgbRed: 25.0 / 255, green: 21.0 / 255, blue: 21.0 / 255, alpha: 1)
            : NSColor(srgbRed: 234.0 / 255, green: 238.0 / 255, blue: 242.0 / 255, alpha: 1)
        layer?.backgroundColor = background.cgColor
        viewer.backgroundColor = background
        updatePaperAppearance()

        guard self.autoCrop != autoCrop else { return }
        self.autoCrop = autoCrop
        if autoCrop, let data = originalData {
            if detectedBoxes != nil { updateCropBoxes() } else { beginCropAnalysis(data) }
        } else {
            cropAnalysis?.cancel()
            cropAnalysis = nil
            cropAnalysisID = nil
            updateCropBoxes(restoring: pageCount > 0 ? takePendingReadingState() : nil)
        }
    }

    func printDocument() {
        guard let data = originalData, let document = PDFDocument(data: data),
              let operation = document.printOperation(for: NSPrintInfo.shared,
                                                      scalingMode: .pageScaleDownToFit, autoRotate: true) else { return }
        if let url = displayedURL { operation.jobTitle = url.deletingPathExtension().lastPathComponent }
        if let window {
            operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        } else {
            operation.run()
        }
    }

    func readingState() -> PDFReadingState? {
        guard let number = currentPageNumber, let page = viewer.currentPage else { return nil }
        let zoom = Double(viewer.scaleFactor)
        guard zoom.isFinite, zoom > 0 else { return nil }
        let point = (viewer.documentView?.enclosingScrollView?.contentView).flatMap { clip -> CGPoint? in
            guard !clip.bounds.isEmpty else { return nil }
            let center = CGPoint(x: clip.bounds.midX, y: clip.bounds.midY)
            let point = viewer.convert(viewer.convert(center, from: clip), to: page)
            return point.x.isFinite && point.y.isFinite ? point : nil
        }
        return PDFReadingState(page: number, zoom: zoom, fitWidth: viewer.autoScales,
                               x: point.map { Double($0.x) }, y: point.map { Double($0.y) })
    }

    func restoreReadingState(_ state: PDFReadingState) {
        guard state.page > 0, state.zoom.isFinite, state.zoom > 0 else { return }
        pendingReadingState = pageCount == 0 || cropAnalysis != nil ? state : nil
        if pageCount > 0 { restore(state) }
    }

    /// Reloads a newly published copy, leaving a readable preview in place if its replacement is incomplete.
    func display(_ url: URL?) {
        rememberPosition()
        guard let url else {
            clear(message: "等待首次编译")
            return
        }

        let key = url.standardizedFileURL
        // PDFKit can recover enough of a truncated PDF to report a positive page count.
        guard let data = try? Data(contentsOf: url),
              data.suffix(1024).range(of: Data("%%EOF".utf8)) != nil,
              let document = PDFDocument(data: data), !document.isLocked, document.pageCount > 0 else {
            if key != displayedURL {
                clear(message: "无法读取 PDF 预览")
            }
            return
        }

        clearHighlight()
        resetCropAnalysis()
        displayedURL = key
        originalData = data
        viewer.document = document
        updatePaperAppearance()
        emptyLabel.isHidden = true

        if let position = positions[key] {
            restore(position)
        } else {
            viewer.autoScales = true
        }
        if autoCrop { beginCropAnalysis(data) }
        if let pending = takePendingReadingState() { restoreReadingState(pending) }
        updateControls()
    }

    /// SyncTeX uses 1-based page numbers and a top-left origin in physical page space.
    func show(page pageNumber: Int, x: Double, y: Double, width: Double, height: Double) {
        guard let document = viewer.document, pageNumber > 0, pageNumber <= document.pageCount,
              let page = document.page(at: pageNumber - 1),
              x.isFinite, y.isFinite, width.isFinite, height.isFinite else { return }

        let media = page.bounds(for: .mediaBox)
        let boxHeight = max(3, height)
        let rect = CGRect(x: media.minX + x, y: media.maxY - y - boxHeight,
                          width: max(6, width), height: boxHeight)
            .intersection(page.bounds(for: viewer.displayBox))
        guard !rect.isEmpty, !rect.isNull else { return }

        pendingReadingState = nil
        clearHighlight()
        let annotation = PDFAnnotation(bounds: rect, forType: .square, withProperties: nil)
        annotation.interiorColor = .systemYellow.withAlphaComponent(0.25)
        annotation.color = .systemOrange.withAlphaComponent(0.88)
        let border = PDFBorder()
        border.lineWidth = 1
        annotation.border = border
        annotation.shouldPrint = false
        page.addAnnotation(annotation)
        viewer.annotationsChanged(on: page)
        highlight = (page, annotation)
        viewer.go(to: rect.insetBy(dx: -10, dy: -16), on: page)

        highlightTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.clearHighlight()
        }
    }

    private func configure() {
        wantsLayer = true
        viewer.displayMode = .singlePageContinuous
        viewer.backgroundColor = .underPageBackgroundColor
        viewer.minScaleFactor = 0.2
        viewer.maxScaleFactor = 3
        viewer.autoScales = true
        viewer.onSourceClick = { [weak self] page, x, y in self?.onInverse?(page, x, y) }

        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        pageField.alignment = .center
        pageField.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        pageField.controlSize = .small
        pageField.target = self
        pageField.action = #selector(goToTypedPage)
        pageField.setAccessibilityLabel("PDF 页码")
        pageCountLabel.setAccessibilityLabel("PDF 总页数")
        zoomLabel.setAccessibilityLabel("PDF 缩放比例")
        for label in [pageCountLabel, zoomLabel] {
            label.font = pageField.font
            label.textColor = .secondaryLabelColor
        }

        let controls = NSStackView(views: [previousButton, pageField, pageCountLabel, nextButton,
                                          NSView(), zoomOutButton, zoomLabel, zoomInButton, fitButton])
        controls.orientation = .horizontal
        controls.alignment = .centerY
        controls.spacing = 3
        controls.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 6)

        let separator = NSBox()
        separator.boxType = .separator
        for view in [viewer, emptyLabel, separator, controls] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            viewer.topAnchor.constraint(equalTo: topAnchor),
            viewer.leadingAnchor.constraint(equalTo: leadingAnchor),
            viewer.trailingAnchor.constraint(equalTo: trailingAnchor),
            viewer.bottomAnchor.constraint(equalTo: separator.topAnchor),
            emptyLabel.centerXAnchor.constraint(equalTo: viewer.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: viewer.centerYAnchor),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1),
            separator.bottomAnchor.constraint(equalTo: controls.topAnchor),
            controls.leadingAnchor.constraint(equalTo: leadingAnchor),
            controls.trailingAnchor.constraint(equalTo: trailingAnchor),
            controls.bottomAnchor.constraint(equalTo: bottomAnchor),
            controls.heightAnchor.constraint(equalToConstant: 29),
            pageField.widthAnchor.constraint(equalToConstant: 34)
        ])

        NotificationCenter.default.addObserver(self, selector: #selector(updateControls),
                                               name: .PDFViewPageChanged, object: viewer)
        NotificationCenter.default.addObserver(self, selector: #selector(updateControls),
                                               name: .PDFViewScaleChanged, object: viewer)
        NotificationCenter.default.addObserver(self, selector: #selector(didScroll(_:)),
                                               name: NSScrollView.didLiveScrollNotification, object: nil)
        updateControls()
    }

    private func button(_ symbol: String, title: String, action: Selector) -> NSButton {
        let control = NSButton(title: title, target: self, action: action)
        control.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        control.imagePosition = .imageOnly
        control.isBordered = false
        control.controlSize = .small
        control.toolTip = title
        control.setAccessibilityLabel(title)
        control.widthAnchor.constraint(equalToConstant: 23).isActive = true
        return control
    }

    private func clear(message: String) {
        clearHighlight()
        resetCropAnalysis()
        pendingReadingState = nil
        displayedURL = nil
        originalData = nil
        viewer.document = nil
        emptyLabel.stringValue = message
        emptyLabel.isHidden = false
        updateControls()
    }

    private func clearHighlight() {
        highlightTimer?.cancel()
        highlightTimer = nil
        if let (page, annotation) = highlight {
            page.removeAnnotation(annotation)
            viewer.annotationsChanged(on: page)
            highlight = nil
        }
    }

    private func rememberPosition() {
        guard let url = displayedURL, let position = readingState() else { return }
        positions[url] = position
    }

    private func takePendingReadingState() -> PDFReadingState? {
        let pending = pendingReadingState
        pendingReadingState = nil
        return pending
    }

    private func restore(_ position: PDFReadingState) {
        guard let document = viewer.document, document.pageCount > 0,
              let page = document.page(at: min(position.page, document.pageCount) - 1) else { return }
        viewer.autoScales = position.fitWidth
        if !position.fitWidth { viewer.scaleFactor = CGFloat(position.zoom) }
        viewer.go(to: page)
        guard position.page <= document.pageCount, let x = position.x, let y = position.y,
              x.isFinite, y.isFinite, let scroll = viewer.documentView?.enclosingScrollView else { return }
        let clip = scroll.contentView
        let bounds = page.bounds(for: viewer.displayBox)
        let point = CGPoint(x: min(max(x, bounds.minX), bounds.maxX), y: min(max(y, bounds.minY), bounds.maxY))
        let pointInClip = clip.convert(viewer.convert(point, from: page), from: viewer)
        let origin = CGPoint(x: pointInClip.x - clip.bounds.width / 2, y: pointInClip.y - clip.bounds.height / 2)
        clip.scroll(to: clip.constrainBoundsRect(CGRect(origin: origin, size: clip.bounds.size)).origin)
        scroll.reflectScrolledClipView(clip)
    }

    private func updatePaperAppearance() {
        let documentView = viewer.documentView
        if filteredDocumentView !== documentView {
            filteredDocumentView?.contentFilters = []
            filteredDocumentView = documentView
        }
        documentView?.contentFilters = invertPage ? Self.paperFilter().map { [$0] } ?? [] : []
    }

    private static func paperFilter() -> CIFilter? {
        func linear(_ byte: Double) -> Double {
            let value = byte / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let ink = SIMD3<Double>(linear(216), linear(204), linear(200))
        let paper = SIMD3<Double>(linear(44), linear(37), linear(37))
        let range = paper - ink
        return CIFilter(name: "CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: range.x, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: range.y, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: range.z, w: 0),
            "inputBiasVector": CIVector(x: ink.x, y: ink.y, z: ink.z, w: 0)
        ])
    }

    private func resetCropAnalysis() {
        cropAnalysis?.cancel()
        cropAnalysis = nil
        cropAnalysisID = nil
        originalBoxes = []
        detectedBoxes = nil
        pageLayouts = []
    }

    private func beginCropAnalysis(_ data: Data) {
        guard cropAnalysis == nil, let document = viewer.document, let url = displayedURL else { return }
        if originalBoxes.isEmpty {
            originalBoxes = (0..<document.pageCount).map { document.page(at: $0)?.bounds(for: .cropBox) ?? .zero }
        }
        let id = UUID()
        cropAnalysisID = id
        cropAnalysis = Task.detached(priority: .utility) { [weak self] in
            async let layouts = PDFPageLayout.read(for: url)
            let boxes = PDFEdgeCrop.detect(in: data)
            let result = await layouts
            if !Task.isCancelled { await self?.finishCropAnalysis(boxes, layouts: result, id: id) }
        }
    }

    private func finishCropAnalysis(_ boxes: [CGRect?], layouts: [PDFPageLayout], id: UUID) {
        guard cropAnalysisID == id else { return }
        cropAnalysis = nil
        cropAnalysisID = nil
        detectedBoxes = boxes
        pageLayouts = layouts
        if autoCrop { updateCropBoxes(restoring: takePendingReadingState()) }
    }

    private func updateCropBoxes(restoring requested: PDFReadingState? = nil) {
        guard let document = viewer.document, originalBoxes.count == document.pageCount else { return }
        let position = requested ?? readingState()
        var changed = false
        for (index, original) in originalBoxes.enumerated() {
            guard !original.isEmpty, let page = document.page(at: index) else { continue }
            var box = original
            if autoCrop, page.rotation == 0 {
                if let detectedBoxes, detectedBoxes.indices.contains(index), let candidate = detectedBoxes[index] {
                    box = candidate
                }
                if pageLayouts.count == document.pageCount,
                   let horizontal = pageLayouts[index].horizontalRange(media: page.bounds(for: .mediaBox), original: original) {
                    box.origin.x = horizontal.lowerBound
                    box.size.width = horizontal.upperBound - horizontal.lowerBound
                }
                for annotation in page.annotations where annotation !== highlight?.annotation {
                    box = box.union(annotation.bounds)
                }
                box = box.intersection(original)
            }
            if !box.isEmpty, box != page.bounds(for: .cropBox) {
                page.setBounds(box, for: .cropBox)
                changed = true
            }
        }
        guard changed else {
            if let requested { restore(requested) }
            return
        }
        let fit = viewer.autoScales
        if fit { viewer.autoScales = false }
        viewer.layoutDocumentView()
        if let position { restore(position) } else { viewer.autoScales = fit }
        updateControls()
    }

    @objc private func updateControls() {
        let count = viewer.document?.pageCount ?? 0
        if let document = viewer.document, let page = viewer.currentPage, pageField.currentEditor() == nil {
            let index = document.index(for: page)
            pageField.stringValue = (0..<count).contains(index) ? String(index + 1) : ""
        } else if count == 0 {
            pageField.stringValue = ""
        }
        pageField.isEnabled = count > 0
        pageCountLabel.stringValue = count > 0 ? "/ \(count)" : ""
        previousButton.isEnabled = viewer.canGoToPreviousPage
        nextButton.isEnabled = viewer.canGoToNextPage
        zoomOutButton.isEnabled = count > 0 && (viewer.canZoomOut || viewer.autoScales)
        zoomInButton.isEnabled = count > 0 && (viewer.canZoomIn || viewer.autoScales)
        fitButton.isEnabled = count > 0
        zoomLabel.stringValue = count > 0 ? Double(viewer.scaleFactor).formatted(.percent.precision(.fractionLength(0))) : ""
    }

    @objc private func goToTypedPage() {
        if let number = Int(pageField.stringValue), number > 0,
           let document = viewer.document, number <= document.pageCount,
           let page = document.page(at: number - 1) {
            noteUserNavigation()
            viewer.go(to: page)
        }
        window?.makeFirstResponder(viewer)
        updateControls()
    }

    @objc private func previousPage() { noteUserNavigation(); viewer.goToPreviousPage(self) }
    @objc private func nextPage() { noteUserNavigation(); viewer.goToNextPage(self) }
    @objc private func fitWidth() { noteUserNavigation(); viewer.autoScales = true; updateControls() }
    @objc private func zoomOut() { setZoom(viewer.scaleFactor / 1.15) }
    @objc private func zoomIn() { setZoom(viewer.scaleFactor * 1.15) }

    private func setZoom(_ scale: CGFloat) {
        noteUserNavigation()
        viewer.autoScales = false
        viewer.scaleFactor = scale
        updateControls()
    }

    @objc private func didScroll(_ notification: Notification) {
        guard let scroll = notification.object as? NSScrollView,
              scroll === viewer.documentView?.enclosingScrollView else { return }
        noteUserNavigation()
    }

    private func noteUserNavigation() {
        pendingReadingState = nil
        onUserScroll?()
    }
}

private struct PDFPageLayout: Decodable, Sendable {
    let paperWidth: Double
    let paperHeight: Double
    let left: Double
    let width: Double

    static func read(for url: URL) async -> [Self] {
        var request = BridgeRequest("pageLayouts")
        request.pdfPath = url.path
        return (try? await Bridge.required(request)) ?? []
    }

    func horizontalRange(media: CGRect, original: CGRect) -> ClosedRange<CGFloat>? {
        let hasRecordedPaper = paperWidth > 0 || paperHeight > 0
        if hasRecordedPaper && (abs(media.width - paperWidth) > 2 || abs(media.height - paperHeight) > 2) { return nil }
        let first = media.minX + left
        let last = first + width
        guard first.isFinite, last.isFinite, width > 0,
              first >= original.minX - 1, last <= original.maxX + 1 else { return nil }
        return max(original.minX, first - 6)...min(original.maxX, last + 6)
    }
}

private enum PDFEdgeCrop {
    static func detect(in data: Data) -> [CGRect?] {
        guard let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider),
              document.numberOfPages > 0 else { return [] }
        var boxes: [CGRect?] = []
        for number in 1...document.numberOfPages {
            if Task.isCancelled { return [] }
            let page = document.page(at: number)
            boxes.append(page.flatMap(detectEdges(of:)))
        }
        return boxes
    }

    private static func detectEdges(of page: CGPDFPage) -> CGRect? {
        let bounds = page.getBoxRect(.cropBox)
        guard page.rotationAngle == 0, !bounds.isEmpty,
              bounds.width.isFinite, bounds.height.isFinite else { return nil }
        let scale = min(0.7, 640 / max(bounds.width, bounds.height))
        let width = max(1, Int(ceil(bounds.width * scale)))
        let height = max(1, Int(ceil(bounds.height * scale)))
        var pixels = [UInt8](repeating: 255, count: width * height)
        let scaledX = CGFloat(width) / bounds.width
        let scaledY = CGFloat(height) / bounds.height
        let rendered = pixels.withUnsafeMutableBytes { storage -> Bool in
            guard let context = CGContext(data: storage.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.scaleBy(x: scaledX, y: scaledY)
            context.translateBy(x: -bounds.minX, y: -bounds.minY)
            context.drawPDFPage(page)
            return true
        }
        guard rendered else { return nil }

        var first = height
        var last = -1
        for y in 0..<height where pixels[(y * width)..<((y + 1) * width)].contains(where: { $0 < 247 }) {
            first = min(first, y)
            last = y
        }
        guard first <= last else { return nil }
        let top = min(bounds.maxY, bounds.maxY - CGFloat(first) / scaledY + 6)
        let bottom = max(bounds.minY, bounds.maxY - CGFloat(last + 1) / scaledY - 6)
        return CGRect(x: bounds.minX, y: bottom, width: bounds.width, height: top - bottom)
    }
}

@MainActor
private final class SourcePDFView: PDFView {
    var onSourceClick: ((Int, Double, Double) -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        // PDFKit has a document view below this view. Route only the source-navigation gesture here.
        if let event = NSApp.currentEvent, sourceLocation(for: event) != nil { return self }
        return hit
    }

    override func mouseDown(with event: NSEvent) {
        if let (page, x, y) = sourceLocation(for: event), let onSourceClick {
            onSourceClick(page, x, y)
        } else {
            super.mouseDown(with: event)
        }
    }

    private func sourceLocation(for event: NSEvent) -> (Int, Double, Double)? {
        guard onSourceClick != nil, event.type == .leftMouseDown, event.modifierFlags.contains(.command),
              event.window === window, let document else { return nil }
        let viewPoint = convert(event.locationInWindow, from: nil)
        guard let page = page(for: viewPoint, nearest: false) else { return nil }
        let index = document.index(for: page)
        let pagePoint = convert(viewPoint, to: page)
        guard (0..<document.pageCount).contains(index), page.bounds(for: displayBox).contains(pagePoint) else { return nil }
        let media = page.bounds(for: .mediaBox)
        return (index + 1, pagePoint.x - media.minX, media.maxY - pagePoint.y)
    }
}
