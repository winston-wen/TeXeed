import AppKit
import CryptoKit
import ImageIO
import PDFKit
import os

struct PDFReadingState: Codable, Equatable {
    let page: Int
    let zoom: Double
    let fitWidth: Bool
    // The viewport center in unrotated PDF page coordinates.
    let x: Double?
    let y: Double?
}

@MainActor
final class PDFPreview: NSView, ReadingDragSurface {
    private static let previewPointsPerPDFPoint: CGFloat = 96 / 72
    private static let minimumManualScale = 0.2 * previewPointsPerPDFPoint
    var onInverse: ((Int, Double, Double) -> Void)?
    var appendExport: ((NSMenu) -> Void)?
    var onFollowCaret: ((PDFPoint) -> Void)?
    var onFollowViewport: ((PDFPoint) -> Void)?
    var allowsBidirectionalFollow: (() -> Bool)?
    var onUserScroll: (() -> Void)?
    var onUserInteraction: (() -> Void)?
    var onReadingNavigationRequested: (() -> Void)?
    var onHorizontalKeyboardScroll: (() -> Void)?
    struct ActiveInput {
        let isCurrent: () -> Bool
    }
    typealias ActivatedAction = (ActiveInput) -> Void
    var onActivate: ((ActivatedAction?) -> Void)?
    var annotationDestinations: (() -> [AIAnnotationDestination])?
    private var annotationDestinationID: String?
    private(set) var capturedDestinationID: String?
    var onAnnotateSelection: (([AIPDFQuote], String) -> Void)?
    var onAnnotationModeChanged: ((Bool) -> Void)?
    var onAnnotationError: ((String) -> Void)?
    var onEditPendingAnnotation: ((String, NSView) -> Void)? {
        get { pendingAnnotationPins.onEdit }
        set { pendingAnnotationPins.onEdit = newValue }
    }
    func setPendingAnnotations(_ pins: [PDFPendingAnnotation]) { pendingAnnotationPins.setTargets(pins) }
    private(set) var annotationAnchor: NSRect?
    var pageCount: Int { viewer.document?.pageCount ?? 0 }
    var isAutomaticWidth: Bool { automaticWidth }
    var previewZoom: Double { Double(viewer.scaleFactor / Self.previewPointsPerPDFPoint) }
    private(set) var maximumAutomaticWidth: Double = 30
    var currentPageNumber: Int? {
        guard let document = viewer.document, let page = viewer.currentPage else { return nil }
        let index = document.index(for: page)
        return (0..<document.pageCount).contains(index) ? index + 1 : nil
    }

    // Watch only the page surface that owns the annotation. Adjacent PDF panes scroll independently.
    func observeAnnotationContext(_ invalidate: @escaping @MainActor () -> Void) -> [NSObjectProtocol] {
        let center = NotificationCenter.default
        let initialZoom = previewZoom
        var tokens = [center.addObserver(forName: .PDFViewScaleChanged, object: viewer, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if self?.previewZoom != initialZoom { invalidate() }
            }
        }]
        if let clip = viewer.documentView?.enclosingScrollView?.contentView {
            let initialBounds = clip.bounds
            clip.postsBoundsChangedNotifications = true
            tokens.append(center.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak clip] _ in
                MainActor.assumeIsolated {
                    if clip?.bounds != initialBounds { invalidate() }
                }
            })
        }
        return tokens
    }

    private let viewer = SourcePDFView()
    private let annotationOverlay = PDFAnnotationOverlay()
    private let pendingAnnotationPins = PDFPendingAnnotationPins()
    private let emptyLabel = NSTextField(labelWithString: "等待首次编译")
    var statusText: String { pageCount > 0 ? "" : emptyLabel.stringValue }
    weak var navigationFooter: PDFPreviewStatusBar?

    // PDFKit can report the previous page after a direct clip scroll.
    var visiblePageNumber: Int? {
        guard let anchor = captureViewportAnchor() else { return currentPageNumber }
        return anchor.document.index(for: anchor.page) + 1
    }

    func jumpToPage(_ number: Int) {
        guard number > 0, let document = viewer.document, number <= document.pageCount,
              let page = document.page(at: number - 1),
              let scroll = viewer.documentView?.enclosingScrollView else { return }
        ReadingAutoScroll.stop(in: scroll)
        onUserInteraction?()
        onReadingNavigationRequested?()
        pendingReadingState = nil
        presentingInitialCrop = false
        clearHighlight()
        let viewport = viewer.convert(scroll.contentView.bounds, from: scroll.contentView)
        let box = page.bounds(for: viewer.displayBox)
        let height = viewer.convert(box, from: page).height
        let x = viewer.convert(viewport.origin, to: page).x
        // Tall sheets start at the top. A shorter sheet is centered in the viewport.
        let y = viewport.height - max(0, (viewport.height - height) / 2)
        restoreViewportAnchor(.init(document: document, page: page, point: NSPoint(x: x, y: box.maxY),
                                    offset: NSPoint(x: 0, y: y), viewportSize: viewport.size))
        noteUserNavigation(followViewport: true)
    }
    var onDocumentStatusChange: (() -> Void)?
    private var displayedURL: URL?
    private var originalData: Data?
    private var autoCrop = false
    private var compressWhitespace = true
    private var sourceDocument: PDFDocument?
    private var compactDocument: PDFDocument?
    private var vectorCrop: PDFVerticalCrop?
    private var automaticWidth = true
    // A drop changes the host width, but the next manual divider adjustment should fit again.
    private var droppedFit: (width: CGFloat, scale: CGFloat)?
    private var widestPage: (index: Int, width: CGFloat)?
    private var cropAnalysis: Task<Void, Never>?
    private var cropAnalysisID: UUID?
    private var originalBoxes: [CGRect] = []
    private var detectedBoxes: [CGRect?]?
    private var pageLayouts: [PDFPageLayout] = []
    private var positions: [URL: PDFReadingState] = [:]
    private var pendingReadingState: PDFReadingState?
    // PDFKit can reposition an offscreen document during layout or detachment.
    // Only the foreground tab owns the persisted reading position.
    private var suspendedReading: PDFReadingState?
    private var presentingInitialCrop = false
    private var annotationCapture: Task<Void, Never>?
    private var marking = false
    private var pointerMonitor: Any?
    private final class SecondaryPress {
        let event: NSEvent
        let document: PDFDocument?
        let location: SourceLocation?
        var released = false
        var isClick = false
        let follows: Bool
        var activeInput: ActiveInput?

        init(event: NSEvent, document: PDFDocument?, location: SourceLocation?, follows: Bool) {
            self.event = event
            self.document = document
            self.location = location
            self.follows = follows
        }
    }
    private var secondaryPress: SecondaryPress?
    private var followPress: (point: NSPoint, location: SourceLocation)?
    private var reportedFollowOrigin: NSPoint?
    private var secondaryMenu: Task<Void, Never>?
    private var highlight: (page: PDFPage, annotation: PDFAnnotation)?
    private var highlightTimer: Task<Void, Never>?
    private var adjustingViewport = false
    private var settingPreviewScale = false
    private weak var paddedScroll: NSScrollView?
    private let scrollerCorner = PDFOverlayScrollerCorner()
    private var ordinaryInsets = NSEdgeInsets()
    private var ordinaryScrollerInsets = NSEdgeInsets()
    private var automaticInsets = true
    private var gutterGeometry: GutterGeometry?
    private var gutters = NSEdgeInsets()
    private var anchorPadding = NSEdgeInsets()

    private struct GutterGeometry: Equatable {
        let document: ObjectIdentifier
        let viewport: NSSize
        let scale: CGFloat
    }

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
        annotationCapture?.cancel()
        secondaryMenu?.cancel()
    }

    override func viewDidHide() {
        super.viewDidHide()
        (window as? TeXeedWindow)?.cancelReadingDrag(for: self)
        secondaryPress = nil
        followPress = nil
        secondaryMenu?.cancel()
        annotationOverlay.cancelDrag()
        if let scroll = viewer.documentView?.enclosingScrollView { ReadingAutoScroll.stop(in: scroll) }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        (window as? TeXeedWindow)?.cancelReadingDrag(for: self)
        if let scroll = viewer.documentView?.enclosingScrollView { ReadingAutoScroll.stop(in: scroll) }
        if let window {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeScreenNotification, object: window)
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
        }
        if let pointerMonitor { NSEvent.removeMonitor(pointerMonitor) }
        pointerMonitor = nil
        secondaryMenu?.cancel()
        secondaryPress = nil
        followPress = nil
        cancelAnnotation()
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(previewScreenChanged),
                                               name: NSWindow.didChangeScreenNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(previewWindowResignedKey(_:)),
                                               name: NSWindow.didResignKeyNotification, object: window)
        pointerMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged,
                                                                    .leftMouseUp, .rightMouseDown,
                                                                    .rightMouseUp, .otherMouseDown,
                                                                    .scrollWheel, .keyDown, .cursorUpdate]) { [weak self] event in
            self?.handlePreviewEvent(event) == true ? nil : event
        }
    }

    @objc private func previewWindowResignedKey(_ notification: Notification) {
        annotationOverlay.cancelDrag()
    }

    func applyAppearance(dark: Bool, invert: Bool, autoCrop: Bool, compress: Bool = true) {
        pendingAnnotationPins.applyPalette(dark: dark)
        appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let background: NSColor = dark
            ? NSColor(srgbRed: 25.0 / 255, green: 21.0 / 255, blue: 21.0 / 255, alpha: 1)
            : NSColor(srgbRed: 234.0 / 255, green: 238.0 / 255, blue: 242.0 / 255, alpha: 1)
        layer?.backgroundColor = background.cgColor
        viewer.backgroundColor = background
        viewer.setDarkPaper(dark && invert)

        let changed = self.autoCrop != autoCrop || (autoCrop && compressWhitespace != compress)
        compressWhitespace = compress
        guard changed else { return }
        droppedFit = nil
        self.autoCrop = autoCrop
        viewer.maxScaleFactor = (autoCrop ? 8 : 3) * Self.previewPointsPerPDFPoint
        if autoCrop, let data = originalData {
            if vectorCrop != nil || detectedBoxes != nil { updateCropBoxes() } else { beginCropAnalysis(data) }
        } else {
            cropAnalysis?.cancel()
            cropAnalysis = nil
            cropAnalysisID = nil
            updateCropBoxes(restoring: pageCount > 0 ? takePendingReadingState() : nil)
        }
    }

    func capturePrintViewport(for path: String? = nil) -> PDFPrintViewport? {
        guard pageCount > 0, path == nil || displayedURL?.path == path else { return nil }
        let index = captureViewportAnchor().map { $0.document.index(for: $0.page) } ?? ((currentPageNumber ?? 1) - 1)
        var region: CGRect?
        if let page = viewer.document?.page(at: index), let clip = viewer.documentView?.enclosingScrollView?.contentView {
            let viewport = viewer.convert(clip.bounds, from: clip)
            let clipped = viewer.convert(viewport, to: page).intersection(page.bounds(for: viewer.displayBox))
            if !clipped.isNull, !clipped.isEmpty {
                let source = sourceRegions(for: clipped, on: index).reduce(CGRect.null) { $0.union($1) }
                if !source.isNull { region = source }
            }
        }
        return PDFPrintViewport(pageIndex: index, visiblePageRect: region)
    }

    func printDocument() {
        guard window?.attachedSheet == nil, let data = originalData, let viewport = capturePrintViewport() else { return }
        do {
            let snapshot = try PDFPrintSource(data: data, title: displayedURL?.deletingPathExtension().lastPathComponent ?? "TeXeed",
                                              readingPage: viewport.pageIndex, visiblePageRect: viewport.visiblePageRect,
                                              originalURL: displayedURL)
            AdvancedPrintWindow.open(source: snapshot, owner: window)
        } catch {
            let alert = NSAlert(error: error)
            if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
        }
    }

    func focusReading() {
        window?.makeFirstResponder(marking ? annotationOverlay : viewer)
    }

    func beginAnnotation() {
        guard canMark, !marking else { return }
        annotationOverlay.clearSelection()
        marking = true
        window?.makeFirstResponder(annotationOverlay)
        onAnnotationModeChanged?(true)
        annotationOverlay.updateCursor(marking: marking)
        pendingAnnotationPins.isMarking = marking
    }

    func cancelAnnotation() {
        annotationCapture?.cancel()
        annotationCapture = nil
        clearAnnotationSelection()
    }

    func endAnnotationMode() {
        guard marking else { return }
        clearAnnotationSelection()
    }

    private func clearAnnotationSelection() {
        secondaryMenu?.cancel()
        secondaryMenu = nil
        annotationOverlay.clearSelection()
        guard marking else { return }
        marking = false
        annotationDestinationID = nil
        annotationOverlay.updateCursor(marking: false)
        pendingAnnotationPins.isMarking = false
        if window?.firstResponder === annotationOverlay { window?.makeFirstResponder(viewer) }
        onAnnotationModeChanged?(false)
    }

    func suspendTabReading() {
        guard suspendedReading == nil, displayedURL != nil else { return }
        suspendedReading = pendingReadingState ?? readingState()
    }

    func resumeTabReading() {
        guard let saved = suspendedReading else { return }
        suspendedReading = nil
        // Keep a stationary document untouched, including selections and momentum.
        if let current = readingState(), current.page == saved.page, current.fitWidth == saved.fitWidth,
           saved.fitWidth || abs(current.zoom - saved.zoom) < 0.0001,
           let x = current.x, let y = current.y, let sx = saved.x, let sy = saved.y,
           hypot(x - sx, y - sy) * current.zoom < 0.5 { return }
        restoreReadingState(saved)
    }

    func readingState() -> PDFReadingState? {
        if let suspendedReading { return suspendedReading }
        guard let number = currentPageNumber else { return nil }
        let zoom = Double(viewer.scaleFactor)
        guard zoom.isFinite, zoom > 0 else { return nil }
        let anchor = captureViewportAnchor()
        guard let anchor else { return PDFReadingState(page: number, zoom: zoom, fitWidth: automaticWidth, x: nil, y: nil) }
        let index = anchor.document.index(for: anchor.page)
        let source = cropMap(on: index)?.sourcePoint(for: anchor.point) ?? anchor.point
        return PDFReadingState(page: index + 1, zoom: zoom, fitWidth: automaticWidth, x: source.x, y: source.y)
    }

    func restoreReadingState(_ state: PDFReadingState) {
        guard state.page > 0, state.zoom.isFinite, state.zoom > 0 else { return }
        suspendedReading = nil
        presentingInitialCrop = false
        pendingReadingState = pageCount == 0 || cropAnalysis != nil ? state : nil
        if pageCount > 0 { restore(state) }
    }

    /// Reloads a newly published copy, leaving a readable preview in place if its replacement is incomplete.
    func display(_ url: URL?) {
        if url?.standardizedFileURL != displayedURL { navigationFooter?.finishEditing() }
        rememberPosition()
        guard let url else {
            clear(message: "等待首次编译")
            return
        }

        let key = url.standardizedFileURL
        let incoming = try? Data(contentsOf: url)
        // Selecting or recompiling can publish the same PDF more than once.
        // Keep its PDFKit document and any page draws it already queued.
        if key == displayedURL, let incoming, incoming == originalData { return }
        // PDFKit can recover enough of a truncated PDF to report a positive page count.
        guard let data = incoming,
              data.suffix(1024).range(of: Data("%%EOF".utf8)) != nil,
              let document = PDFDocument(data: data), !document.isLocked, document.pageCount > 0 else {
            if key != displayedURL {
                clear(message: "无法读取 PDF 预览")
            }
            return
        }

        if key != displayedURL, let scroll = viewer.documentView?.enclosingScrollView { ReadingAutoScroll.stop(in: scroll) }
        (window as? TeXeedWindow)?.cancelReadingDrag(for: self)
        cancelAnnotation()
        clearHighlight()
        releaseViewportPadding()
        resetCropAnalysis()
        droppedFit = nil
        suspendedReading = nil
        displayedURL = key
        originalData = data
        sourceDocument = document
        pendingAnnotationPins.setSource(data)
        widestPage = nil
        viewer.document = document
        emptyLabel.isHidden = true

        if let position = positions[key] {
            restore(position)
        } else {
            presentingInitialCrop = autoCrop && pendingReadingState == nil
            automaticWidth = true
            updateAutomaticScale()
            showInitialPaper()
        }
        if autoCrop { beginCropAnalysis(data) }
        if let pending = takePendingReadingState() { restoreReadingState(pending) }
        refreshPendingAnnotationPlacement()
        onDocumentStatusChange?()
    }

    /// SyncTeX uses 1-based page numbers and a top-left origin in physical page space.
    func showAnnotationRegion(_ region: AIPDFPosition) {
        guard let page = sourceDocument?.page(at: region.page - 1) else { return }
        let media = page.bounds(for: .mediaBox)
        show(page: region.page, x: region.x - media.minX, y: media.maxY - region.y - region.height,
             width: region.width, height: region.height)
    }

    func show(page pageNumber: Int, x: Double, y: Double, width: Double, height: Double) {
        guard let document = viewer.document, pageNumber > 0, pageNumber <= document.pageCount,
              let page = document.page(at: pageNumber - 1),
              let original = sourceDocument?.page(at: pageNumber - 1),
              x.isFinite, y.isFinite, width.isFinite, height.isFinite else { return }

        let media = original.bounds(for: .mediaBox)
        let boxHeight = max(3, height)
        let source = CGRect(x: media.minX + x, y: media.maxY - y - boxHeight, width: max(6, width), height: boxHeight)
        let rect = (cropMap(on: pageNumber - 1)?.displayRegions(for: source).reduce(CGRect.null) { $0.union($1) } ?? source)
            .intersection(page.bounds(for: viewer.displayBox))
        guard !rect.isEmpty, !rect.isNull else { return }

        pendingReadingState = nil
        presentingInitialCrop = false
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

    /// Keep zoom and horizontal position. Unlike explicit SyncTeX, following does not mark the paper.
    func followSource(_ point: PDFPoint, centerBounds: Bool, pageStart: Bool) {
        guard let document = viewer.document, point.page > 0, point.page <= document.pageCount,
              let page = document.page(at: point.page - 1),
              let original = sourceDocument?.page(at: point.page - 1),
              let clip = viewer.documentView?.enclosingScrollView?.contentView else { return }
        let media = original.bounds(for: .mediaBox)
        let source = NSPoint(x: media.minX + point.x + (centerBounds ? max(0, point.width ?? 0) / 2 : 0),
                             y: media.maxY - point.y - (centerBounds ? max(0, point.height ?? 0) / 2 : 0))
        guard source.x.isFinite, source.y.isFinite else { return }
        let bounds = page.bounds(for: viewer.displayBox)
        let viewport = viewer.convert(clip.bounds, from: clip)
        let mapped = cropMap(on: point.page - 1)?.displayPoint(for: source) ?? source
        // The x coordinates already align, so restoring this anchor only moves vertically.
        let x = viewer.convert(viewport.origin, to: page).x
        let paperY = pageStart ? bounds.maxY : min(max(mapped.y, bounds.minY), bounds.maxY)
        let offsetY = pageStart ? viewport.height - (autoCrop ? 13 : 1) : viewport.height / 2
        pendingReadingState = nil
        presentingInitialCrop = false
        clearHighlight()
        restoreViewportAnchor(.init(document: document, page: page, point: NSPoint(x: x, y: paperY),
                                    offset: NSPoint(x: 0, y: offsetY), viewportSize: viewport.size))
    }

    private func configure() {
        wantsLayer = true
        viewer.displayMode = .singlePageContinuous
        viewer.backgroundColor = .underPageBackgroundColor
        viewer.minScaleFactor = Self.minimumManualScale
        viewer.maxScaleFactor = 3 * Self.previewPointsPerPDFPoint
        viewer.autoScales = false
        updatePageSpacing()
        viewer.contextMenu = { [weak self] event in self?.contextMenu(at: event.locationInWindow) }
        viewer.willNavigateFromKeyboard = { [weak self] in
            guard let self else { return }
            pendingReadingState = nil
            presentingInitialCrop = false
            onUserInteraction?()
            onReadingNavigationRequested?()
        }
        viewer.didScrollFromKeyboard = { [weak self] claimsReading in
            guard let self else { return }
            if claimsReading { noteUserNavigation(followViewport: true) }
            else {
                annotationOverlay.refreshAfterScroll()
                onHorizontalKeyboardScroll?()
            }
        }
        viewer.preserveViewportBeforeResize = { [weak self] in
            guard let self, !adjustingViewport, viewer.document != nil else { return nil }
            let anchor = captureViewportAnchor()
            return { [weak self] in self?.refreshAutomaticWidth(retaining: anchor, followingViewportCenter: true) }
        }
        annotationOverlay.viewer = viewer
        pendingAnnotationPins.viewer = viewer
        pendingAnnotationPins.projectPoint = { [weak self] in self?.pendingAnnotationPoint($0) }

        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        for view in [viewer, emptyLabel, annotationOverlay, pendingAnnotationPins] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            viewer.topAnchor.constraint(equalTo: topAnchor),
            viewer.leadingAnchor.constraint(equalTo: leadingAnchor),
            viewer.trailingAnchor.constraint(equalTo: trailingAnchor),
            viewer.bottomAnchor.constraint(equalTo: bottomAnchor),
            annotationOverlay.topAnchor.constraint(equalTo: viewer.topAnchor),
            annotationOverlay.leadingAnchor.constraint(equalTo: viewer.leadingAnchor),
            annotationOverlay.trailingAnchor.constraint(equalTo: viewer.trailingAnchor),
            annotationOverlay.bottomAnchor.constraint(equalTo: viewer.bottomAnchor),
            pendingAnnotationPins.topAnchor.constraint(equalTo: viewer.topAnchor),
            pendingAnnotationPins.leadingAnchor.constraint(equalTo: viewer.leadingAnchor),
            pendingAnnotationPins.trailingAnchor.constraint(equalTo: viewer.trailingAnchor),
            pendingAnnotationPins.bottomAnchor.constraint(equalTo: viewer.bottomAnchor),
            emptyLabel.centerXAnchor.constraint(equalTo: viewer.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: viewer.centerYAnchor)
        ])

        NotificationCenter.default.addObserver(self, selector: #selector(refreshPendingAnnotationPlacement),
                                               name: .PDFViewPageChanged, object: viewer)
        NotificationCenter.default.addObserver(self, selector: #selector(previewScaleChanged),
                                               name: .PDFViewScaleChanged, object: viewer)
        NotificationCenter.default.addObserver(self, selector: #selector(didScroll(_:)),
                                               name: NSScrollView.didLiveScrollNotification, object: nil)
        refreshPendingAnnotationPlacement()
    }

    private func clear(message: String) {
        droppedFit = nil
        (window as? TeXeedWindow)?.cancelReadingDrag(for: self)
        if let scroll = viewer.documentView?.enclosingScrollView { ReadingAutoScroll.stop(in: scroll) }
        releaseViewportPadding()
        cancelAnnotation()
        clearHighlight()
        resetCropAnalysis()
        pendingReadingState = nil
        suspendedReading = nil
        displayedURL = nil
        originalData = nil
        sourceDocument = nil
        pendingAnnotationPins.setSource(nil)
        viewer.document = nil
        emptyLabel.stringValue = message
        emptyLabel.isHidden = false
        refreshPendingAnnotationPlacement()
        onDocumentStatusChange?()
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
        automaticWidth = position.fitWidth
        if position.fitWidth { updateAutomaticScale() }
        else {
            let minimum = min(CGFloat(position.zoom), Self.minimumManualScale)
            if viewer.minScaleFactor != minimum { viewer.minScaleFactor = minimum }
            applyScale(CGFloat(position.zoom))
        }
        let bounds = page.bounds(for: viewer.displayBox)
        let point: CGPoint
        if position.page <= document.pageCount, let x = position.x, let y = position.y, x.isFinite, y.isFinite {
            let source = CGPoint(x: x, y: y)
            let display = cropMap(on: position.page - 1)?.displayPoint(for: source) ?? source
            point = CGPoint(x: min(max(display.x, bounds.minX), bounds.maxX),
                            y: min(max(display.y, bounds.minY), bounds.maxY))
        } else {
            // A saved page without a point must still put that page at the reading center.
            point = CGPoint(x: bounds.midX, y: bounds.midY)
        }
        viewer.go(to: page)
        guard let scroll = viewer.documentView?.enclosingScrollView else { return }
        let viewport = viewer.convert(scroll.contentView.bounds, from: scroll.contentView)
        let center = NSPoint(x: viewport.width / 2, y: viewport.height / 2)
        restoreViewportAnchor(.init(document: document, page: page, point: point, offset: center, viewportSize: viewport.size))
    }

    private func resetCropAnalysis() {
        cropAnalysis?.cancel()
        cropAnalysis = nil
        cropAnalysisID = nil
        presentingInitialCrop = false
        originalBoxes = []
        vectorCrop = nil
        compactDocument = nil
        detectedBoxes = nil
        pageLayouts = []
    }

    private func beginCropAnalysis(_ data: Data) {
        guard cropAnalysis == nil, let document = sourceDocument, let url = displayedURL else { return }
        if originalBoxes.isEmpty {
            originalBoxes = (0..<document.pageCount).map { document.page(at: $0)?.bounds(for: .cropBox) ?? .zero }
        }
        let id = UUID()
        cropAnalysisID = id
        cropAnalysis = Task.detached(priority: .utility) { [weak self] in
            if let geometry = await PDFVerticalCrop.prepare(data: data, url: url) {
                await self?.finishCropAnalysis(geometry, id: id)
            } else if !Task.isCancelled {
                async let layouts = PDFPageLayout.read(for: url)
                let boxes = PDFEdgeCrop.detect(in: data)
                let result = await layouts
                if !Task.isCancelled { await self?.finishCropAnalysis(boxes, layouts: result, id: id) }
            }
        }
    }

    private func finishCropAnalysis(_ geometry: PDFVerticalCrop, id: UUID) {
        guard cropAnalysisID == id else { return }
        cropAnalysis = nil
        cropAnalysisID = nil
        vectorCrop = geometry
        if autoCrop { updateCropBoxes(restoring: takePendingReadingState()) }
    }

    private func cropMap(on index: Int) -> PDFVerticalCrop.Page? {
        guard compactDocument != nil, viewer.document === compactDocument, let pages = vectorCrop?.pages,
              pages.indices.contains(index), let page = pages[index], page.removesGaps else { return nil }
        return page
    }

    private func sourceRegions(for display: CGRect, on index: Int) -> [CGRect] {
        cropMap(on: index)?.sourceRegions(for: display) ?? [display]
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
        guard let original = sourceDocument, originalBoxes.count == original.pageCount else { return }
        let position = requested ?? (presentingInitialCrop && autoCrop ? nil : readingState())
        presentingInitialCrop = false
        if autoCrop, compressWhitespace, compactDocument == nil, let vectorCrop, let originalData {
            compactDocument = PDFCompactDocument.make(originalData: originalData, crop: vectorCrop)
        }
        let document = (autoCrop && compressWhitespace ? compactDocument : nil) ?? original
        let replacesViewerDocument = viewer.document !== document
        var changed = replacesViewerDocument
        for (index, original) in originalBoxes.enumerated() {
            let isCompact = document === compactDocument && vectorCrop?.pages[index]?.removesGaps == true
            guard !original.isEmpty, !isCompact, let page = document.page(at: index) else { continue }
            var box = original
            if autoCrop {
                if let pages = vectorCrop?.pages, pages.indices.contains(index), let map = pages[index] {
                    box = map.edgeBounds
                } else if let detectedBoxes, detectedBoxes.indices.contains(index), let candidate = detectedBoxes[index] {
                    box = candidate
                }
                if page.rotation == 0, pageLayouts.count == document.pageCount,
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
        if replacesViewerDocument {
            clearHighlight()
            cancelAnnotation()
            releaseViewportPadding()
            // Detach the old page views before reattaching a cached PDFKit document.
            viewer.document = nil
            viewer.document = document
        }
        guard changed else {
            if let requested { restore(requested) }
            return
        }
        widestPage = nil
        gutterGeometry = nil
        viewer.layoutDocumentView()
        updatePageSpacing()
        if let position { restore(position) }
        else {
            updateAutomaticScale()
            showInitialPaper()
        }
        refreshPendingAnnotationPlacement()
    }

    @objc private func refreshPendingAnnotationPlacement() {
        pendingAnnotationPins.refreshPlacement()
        navigationFooter?.refreshPages()
    }

    private func pendingAnnotationPoint(_ region: AIPDFPosition) -> (PDFPage, NSPoint)? {
        guard region.page > 0 else { return nil }
        let index = region.page - 1
        guard let source = sourceDocument?.page(at: index),
              let page = viewer.document?.page(at: index) else { return nil }
        let media = source.bounds(for: .mediaBox)
        let point = NSPoint(x: media.minX + (region.pointX ?? region.x), y: media.maxY - (region.pointY ?? region.y))
        guard point.x.isFinite, point.y.isFinite else { return nil }
        let projected = cropMap(on: index)?.displayPoint(for: point) ?? point
        return (page, projected)
    }

    func restoreAfterTabDrop(_ state: PDFReadingState) {
        guard pageCount > 0, viewer.bounds.width > 65 else { return }
        droppedFit = state.fitWidth ? (viewer.bounds.width, CGFloat(state.zoom)) : nil
        restoreReadingState(state)
        navigationFooter?.refreshPages()
    }

    private func fitWidth() {
        droppedFit = nil
        let anchor = captureViewportAnchor()
        noteUserNavigation()
        automaticWidth = true
        refreshAutomaticWidth(retaining: anchor)
    }

    private func setZoom(_ scale: CGFloat, at point: NSPoint? = nil) {
        let anchor = captureViewportAnchor(at: point)
        noteUserNavigation()
        droppedFit = nil
        automaticWidth = false
        if viewer.minScaleFactor != Self.minimumManualScale { viewer.minScaleFactor = Self.minimumManualScale }
        applyScale(min(max(scale, Self.minimumManualScale), viewer.maxScaleFactor))
        if let anchor { restoreViewportAnchor(anchor) }
        else { refreshViewportGutters() }
        refreshPendingAnnotationPlacement()
    }

    func setPreviewZoom(automatic: Bool, ratio: Double) {
        if automatic { fitWidth() }
        else if ratio.isFinite { setZoom(CGFloat(ratio) * Self.previewPointsPerPDFPoint) }
    }

    func setMaximumAutomaticWidth(_ centimeters: Double) {
        guard centimeters.isFinite, (1...200).contains(centimeters), centimeters != maximumAutomaticWidth else { return }
        droppedFit = nil
        maximumAutomaticWidth = centimeters
        if automaticWidth && viewer.document != nil { refreshAutomaticWidth(retaining: captureViewportAnchor()) }
    }

    @objc private func previewScreenChanged() {
        droppedFit = nil
        if automaticWidth { refreshAutomaticWidth(retaining: captureViewportAnchor()) }
    }

    private func refreshAutomaticWidth(retaining anchor: ViewportAnchor?, followingViewportCenter: Bool = false) {
        updateAutomaticScale()
        if let anchor { restoreViewportAnchor(anchor, followViewportCenter: followingViewportCenter) }
        else { refreshViewportGutters() }
        refreshPendingAnnotationPlacement()
    }

    private func widestPaper(in document: PDFDocument) -> (index: Int, width: CGFloat)? {
        if widestPage == nil {
            for index in 0..<document.pageCount {
                guard let page = document.page(at: index) else { continue }
                let size = page.bounds(for: viewer.displayBox).size
                let width = page.rotation.isMultiple(of: 180) ? size.width : size.height
                if width > (widestPage?.width ?? 0) { widestPage = (index, width) }
            }
        }
        return widestPage
    }

    private func updateAutomaticScale() {
        guard automaticWidth, let document = viewer.document, let scroll = viewer.documentView?.enclosingScrollView,
              viewer.bounds.width > 42 else { return }
        if let retained = droppedFit {
            if abs(viewer.bounds.width - retained.width) <= 0.1 {
                let minimum = min(retained.scale, Self.minimumManualScale)
                if viewer.minScaleFactor != minimum { viewer.minScaleFactor = minimum }
                applyScale(retained.scale)
                return
            }
            droppedFit = nil
        }
        guard let width = widestPaper(in: document)?.width else { return }
        let viewportWidth = viewer.convert(scroll.contentView.bounds, from: scroll.contentView).width
        let physicalLimit = pointsPerCentimeter * CGFloat(maximumAutomaticWidth)
        let scale = min(min(viewportWidth - 42, physicalLimit) / width, viewer.maxScaleFactor)
        guard scale.isFinite, scale > 0 else { return }
        let minimum = min(scale, Self.minimumManualScale)
        if viewer.minScaleFactor != minimum { viewer.minScaleFactor = minimum }
        applyScale(scale)
    }

    private func applyScale(_ value: CGFloat) {
        if abs(viewer.scaleFactor - value) > 0.0001 {
            settingPreviewScale = true
            viewer.scaleFactor = value
            settingPreviewScale = false
        }
        updatePageSpacing()
    }

    private func pageSpacing() -> NSEdgeInsets? {
        let scale = viewer.scaleFactor
        guard scale.isFinite, scale > 0 else { return nil }
        // PDFKit measures margins in page space while the preview gap stays fixed on screen.
        let vertical = (autoCrop && (vectorCrop != nil || detectedBoxes != nil) ? 4.0 : 9.0) / scale
        let horizontal = 1 / scale
        let margins = viewer.pageBreakMargins
        guard abs(margins.top - vertical) > 0.0001 || abs(margins.left - horizontal) > 0.0001 else { return nil }
        return NSEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
    }

    private func updatePageSpacing() {
        guard let spacing = pageSpacing() else { return }
        viewer.pageBreakMargins = spacing
        if viewer.document != nil { viewer.layoutDocumentView() }
    }

    @objc private func previewScaleChanged() {
        if !settingPreviewScale, pageSpacing() != nil {
            let anchor = captureViewportAnchor()
            updatePageSpacing()
            if let anchor { restoreViewportAnchor(anchor) }
            else { refreshViewportGutters() }
        }
        refreshPendingAnnotationPlacement()
    }

    private var pointsPerCentimeter: CGFloat {
        guard let screen = window?.screen,
              let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return 72 / 2.54 }
        let millimeters = CGDisplayScreenSize(id.uint32Value).width
        return millimeters.isFinite && millimeters > 0 ? screen.frame.width * 10 / millimeters : 72 / 2.54
    }

    private struct ViewportAnchor {
        let document: PDFDocument
        let page: PDFPage
        let point: NSPoint
        let offset: NSPoint
        let viewportSize: NSSize
    }

    private func captureViewportAnchor(at input: NSPoint? = nil) -> ViewportAnchor? {
        guard let document = viewer.document, let clip = viewer.documentView?.enclosingScrollView?.contentView else { return nil }
        let viewport = viewer.convert(clip.bounds, from: clip)
        guard viewport.width > 0, viewport.height > 0 else { return nil }
        let point = input ?? NSPoint(x: viewport.midX, y: viewport.midY)
        guard let nearest = viewer.page(for: point, nearest: true) else { return nil }
        let index = document.index(for: nearest)
        guard index < document.pageCount else { return nil }
        // In a continuous column the nearest content may be the adjoining page at a gutter.
        var best: (page: PDFPage, screenPoint: NSPoint, distance: CGFloat)?
        for candidate in max(0, index - 1)...min(document.pageCount - 1, index + 1) {
            guard let page = document.page(at: candidate) else { continue }
            let rect = viewer.convert(page.bounds(for: viewer.displayBox), from: page)
            let clamped = NSPoint(x: min(max(point.x, rect.minX), rect.maxX), y: min(max(point.y, rect.minY), rect.maxY))
            let distance = hypot(clamped.x - point.x, clamped.y - point.y)
            if let best, distance >= best.distance { continue }
            best = (page, clamped, distance)
        }
        guard let best else { return nil }
        let pagePoint = viewer.convert(best.screenPoint, to: best.page)
        guard pagePoint.x.isFinite, pagePoint.y.isFinite else { return nil }
        return ViewportAnchor(document: document, page: best.page, point: pagePoint,
                              offset: NSPoint(x: best.screenPoint.x - viewport.minX, y: best.screenPoint.y - viewport.minY),
                              viewportSize: viewport.size)
    }

    private func releaseViewportPadding() {
        scrollerCorner.detach()
        if let scroll = paddedScroll {
            scroll.contentInsets = ordinaryInsets
            scroll.scrollerInsets = ordinaryScrollerInsets
            scroll.automaticallyAdjustsContentInsets = automaticInsets
        }
        paddedScroll = nil
        gutterGeometry = nil
        gutters = NSEdgeInsets()
        anchorPadding = NSEdgeInsets()
    }

    private func showInitialPaper() {
        viewer.layoutSubtreeIfNeeded()
        guard let document = viewer.document, let first = document.page(at: 0) else { return }
        viewer.go(to: first)
        guard let clip = viewer.documentView?.enclosingScrollView?.contentView else { return }
        let viewport = viewer.convert(clip.bounds, from: clip)
        let paper = viewer.convert(first.bounds(for: viewer.displayBox), from: first)
        let top = viewer.convert(NSPoint(x: paper.midX, y: paper.maxY), to: first)
        let offset = NSPoint(x: viewport.width / 2, y: viewport.height - (autoCrop ? 13 : 1))
        restoreViewportAnchor(.init(document: document, page: first, point: top, offset: offset, viewportSize: viewport.size))
    }

    private func refreshViewportGutters() {
        guard !adjustingViewport, let scroll = viewer.documentView?.enclosingScrollView else { return }
        adjustingViewport = true
        defer { adjustingViewport = false }
        anchorPadding = NSEdgeInsets()
        updateViewportGutters(in: scroll)
    }

    private func updateViewportGutters(in scroll: NSScrollView) {
        let clip = scroll.contentView
        let viewport = viewer.convert(clip.frame, from: scroll).size
        guard let document = viewer.document, viewport.width > 0, viewport.height > 0 else { return }
        if paddedScroll !== scroll {
            releaseViewportPadding()
            paddedScroll = scroll
            ordinaryInsets = scroll.contentInsets
            ordinaryScrollerInsets = scroll.scrollerInsets
            automaticInsets = scroll.automaticallyAdjustsContentInsets
            scroll.automaticallyAdjustsContentInsets = false
        }
        let geometry = GutterGeometry(document: ObjectIdentifier(document), viewport: viewport, scale: viewer.scaleFactor)
        if geometry != gutterGeometry,
           let widest = widestPaper(in: document), let wide = document.page(at: widest.index),
           let first = document.page(at: 0), let last = document.page(at: document.pageCount - 1) {
            let displayedWidth = viewer.convert(wide.bounds(for: viewer.displayBox), from: wide).width
            let horizontal = max(21, (viewport.width - displayedWidth) / 2)
            let vertical = max(20, viewport.height / 2) + 1
            // PDFKit expands a short document view to fill the clip. Prime the
            // gutters before measuring its actual paper and native page borders.
            setViewportInsets(NSEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal), on: scroll)
            viewer.layoutSubtreeIfNeeded()
            let canvas = viewer.convert(clip.documentRect, from: clip)
            let leftRight = viewer.convert(wide.bounds(for: viewer.displayBox), from: wide)
            let top = viewer.convert(first.bounds(for: viewer.displayBox), from: first).maxY
            let bottom = viewer.convert(last.bounds(for: viewer.displayBox), from: last).minY
            gutters = NSEdgeInsets(top: max(0, vertical - (canvas.maxY - top)),
                                  left: max(0, horizontal - (leftRight.minX - canvas.minX)),
                                  bottom: max(0, vertical - (bottom - canvas.minY)),
                                  right: max(0, horizontal - (canvas.maxX - leftRight.maxX)))
            gutterGeometry = geometry
        }
        applyViewportPadding(to: scroll)
    }

    private func setViewportInsets(_ insets: NSEdgeInsets, on scroll: NSScrollView) {
        let old = scroll.contentInsets
        if abs(old.top - insets.top) > 0.001 || abs(old.left - insets.left) > 0.001
            || abs(old.bottom - insets.bottom) > 0.001 || abs(old.right - insets.right) > 0.001 {
            scroll.contentInsets = insets
        }
    }

    private func applyViewportPadding(to scroll: NSScrollView) {
        let insets = NSEdgeInsets(top: gutters.top + anchorPadding.top, left: gutters.left + anchorPadding.left,
                                  bottom: gutters.bottom + anchorPadding.bottom, right: gutters.right + anchorPadding.right)
        setViewportInsets(insets, on: scroll)

        // AppKit also applies content insets to its scroller tracks. Keep the
        // tracks at the viewport edges while the paper keeps its scrollable gutters.
        // The unadjusted vertical track can collapse to zero before AppKit adds scroller insets.
        let bottom = min(insets.bottom, scroll.bounds.height - insets.top)
        let scrollerInsets = NSEdgeInsets(top: ordinaryScrollerInsets.top - insets.top,
                                          left: ordinaryScrollerInsets.left - insets.left,
                                          bottom: ordinaryScrollerInsets.bottom - bottom,
                                          right: ordinaryScrollerInsets.right - insets.right)
        if !NSEdgeInsetsEqual(scroll.scrollerInsets, scrollerInsets) {
            scroll.scrollerInsets = scrollerInsets
        }
        scrollerCorner.update(in: scroll)
    }

    private func restoreViewportAnchor(_ anchor: ViewportAnchor, followViewportCenter: Bool = false) {
        guard viewer.document === anchor.document, !adjustingViewport else { return }
        adjustingViewport = true
        defer { adjustingViewport = false }
        viewer.layoutSubtreeIfNeeded()
        guard let scroll = viewer.documentView?.enclosingScrollView else { return }
        anchorPadding = NSEdgeInsets()
        updateViewportGutters(in: scroll)
        let clip = scroll.contentView
        let viewport = viewer.convert(clip.bounds, from: clip)
        guard clip.bounds.width > 0, clip.bounds.height > 0, viewport.width > 0, viewport.height > 0 else { return }
        let shiftX = followViewportCenter ? (viewport.width - anchor.viewportSize.width) / 2 : 0
        let shiftY = followViewportCenter ? (viewport.height - anchor.viewportSize.height) / 2 : 0
        let target = NSPoint(x: min(max(anchor.offset.x + shiftX, 0), viewport.width) + viewport.minX,
                             y: min(max(anchor.offset.y + shiftY, 0), viewport.height) + viewport.minY)
        for _ in 0..<5 {
            let desired = clip.convert(target, from: viewer)
            let actual = clip.convert(viewer.convert(anchor.point, from: anchor.page), from: viewer)
            let dx = actual.x - desired.x, dy = actual.y - desired.y
            let physicalX = viewport.width / clip.bounds.width, physicalY = viewport.height / clip.bounds.height
            if abs(dx * physicalX) < 0.05 && abs(dy * physicalY) < 0.05 { break }
            let proposal = clip.bounds.offsetBy(dx: dx, dy: dy)
            let constrained = clip.constrainBoundsRect(proposal)
            let missingX = (proposal.minX - constrained.minX) * physicalX
            let missingY = (proposal.minY - constrained.minY) * physicalY * (clip.isFlipped ? 1 : -1)
            if abs(missingX) > 0.05 || abs(missingY) > 0.05 {
                // A short document is centered, so extending one edge shifts its center by half as much.
                let content = clip.documentView?.frame.size ?? .zero
                let insets = clip.contentInsets
                let centeredX = content.width + insets.left + insets.right < clip.bounds.width - 0.001
                let centeredY = content.height + insets.top + insets.bottom < clip.bounds.height - 0.001
                addViewportPadding(to: scroll, x: missingX * (centeredX ? 2 : 1), y: missingY * (centeredY ? 2 : 1))
                continue
            }
            clip.scroll(to: constrained.origin)
            scroll.reflectScrolledClipView(clip)
        }
        annotationOverlay.refreshAfterScroll()
        navigationFooter?.refreshPages()
    }

    private func addViewportPadding(to scroll: NSScrollView, x: CGFloat, y: CGFloat) {
        anchorPadding.left += max(0, -x)
        anchorPadding.right += max(0, x)
        anchorPadding.top += max(0, -y)
        anchorPadding.bottom += max(0, y)
        applyViewportPadding(to: scroll)
    }

    @objc private func didScroll(_ notification: Notification) {
        guard let scroll = notification.object as? NSScrollView,
              scroll === viewer.documentView?.enclosingScrollView, !adjustingViewport else { return }
        noteUserNavigation(followViewport: true)
    }

    private func noteUserNavigation(followViewport: Bool = false) {
        pendingReadingState = nil
        presentingInitialCrop = false
        annotationOverlay.refreshAfterScroll()
        navigationFooter?.refreshPages()
        onUserScroll?()
        if followViewport, !marking, allowsBidirectionalFollow?() == true, let onFollowViewport,
           let clip = viewer.documentView?.enclosingScrollView?.contentView {
            reportedFollowOrigin = clip.bounds.origin
            if let anchor = captureViewportAnchor(),
               let point = sourceLocation(in: anchor.document, page: anchor.page, at: anchor.point) {
                onFollowViewport(point.syncPoint)
            }
        }
    }

    private struct SourceLocation {
        let document: PDFDocument
        let page: Int
        let x: Double
        let y: Double
        var syncPoint: PDFPoint { PDFPoint(page: page, x: x, y: y) }
    }

    private var canMark: Bool {
        originalData != nil && pageCount > 0 && annotationCapture == nil && onAnnotateSelection != nil
    }

    func dragScrollTarget(at point: NSPoint, hit: NSView) -> ReadingDragGesture.Target? {
        guard pageCount > 0, let scroll = viewer.documentView?.enclosingScrollView,
              scroll.bounds.contains(scroll.convert(point, from: nil)),
              hit === scroll || hit.isDescendant(of: scroll) || hit.isDescendant(of: pendingAnnotationPins) else { return nil }
        let horizontal = ReadingDragGesture.Target.overflows(.horizontal, in: scroll) ? scroll : nil
        return .init(surface: self, vertical: scroll, horizontal: horizontal, text: nil)
    }

    func readingDragDidStart() {
        secondaryMenu?.cancel()
        secondaryPress = nil
        followPress = nil
        annotationOverlay.cancelDrag()
    }

    func readingDragDidMove(finished: Bool) {
        if finished { noteUserNavigation(followViewport: true) }
        else { onReadingNavigationRequested?() }
    }

    // PDFKit's document view owns its own cursor menus. Resolve the preview under
    // the pointer before AppKit forwards the event to any of those subviews.
    func handlePreviewEvent(_ event: NSEvent) -> Bool {
        if ReadingAutoScroll.consume(event) { return true }
        guard let window, !isHiddenOrHasHiddenAncestor else { return false }
        let windowPoint: NSPoint
        if event.window === window { windowPoint = event.locationInWindow }
        else if (event.type == .scrollWheel || event.type == .otherMouseDown), event.window == nil, window.isKeyWindow {
            windowPoint = window.convertPoint(fromScreen: event.locationInWindow)
        } else { return false }
        if (window as? TeXeedWindow)?.handleReadingDrag(event, only: self) == true { return true }
        switch event.type {
        case .otherMouseDown:
            guard eventHitsViewer(at: windowPoint), let scroll = viewer.documentView?.enclosingScrollView else { return false }
            return ReadingAutoScroll.begin(event, in: scroll, onScrolled: { [weak self] in self?.noteUserNavigation(followViewport: true) }) { [weak self] in
                self?.onUserInteraction?()
                self?.noteUserNavigation()
            }
        case .cursorUpdate:
            guard marking, eventHitsViewer(event) else { return false }
            NSCursor.crosshair.set()
            return true
        case .keyDown:
            guard event.keyCode == 53, marking || annotationOverlay.selectedRegion != nil,
                  let responder = window.firstResponder as? NSView,
                  responder === annotationOverlay || responder === viewer || responder.isDescendant(of: viewer) else { return false }
            clearAnnotationSelection()
            return true
        case .scrollWheel:
            guard event.momentumPhase.isEmpty, eventHitsViewer(at: windowPoint) else { return false }
            onUserInteraction?()
            let modifiers = event.modifierFlags.intersection([.control, .command, .shift, .option])
            if modifiers == .control || modifiers == .command {
                guard viewer.document != nil, event.scrollingDeltaY != 0 else { return false }
                let factor: CGFloat = event.scrollingDeltaY > 0 ? 1.1 : 1 / 1.1
                setZoom(viewer.scaleFactor * factor, at: viewer.convert(windowPoint, from: nil))
                return true
            }
            if event.phase.isEmpty, event.scrollingDeltaY != 0, !marking, allowsBidirectionalFollow?() == true,
               let clip = viewer.documentView?.enclosingScrollView?.contentView {
                // A phase-less mouse wheel need not produce a live-scroll notification.
                let before = clip.bounds.origin
                let document = viewer.document
                reportedFollowOrigin = nil
                DispatchQueue.main.async { [weak self, weak clip] in
                    guard let self, let clip, viewer.document === document, !isHiddenOrHasHiddenAncestor,
                          before != clip.bounds.origin, reportedFollowOrigin != clip.bounds.origin else { return }
                    noteUserNavigation(followViewport: true)
                }
            }
            // AppKit sends the rest of a phased gesture to the view where it began.
            let unphasedWheel = event.phase.isEmpty && (event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0)
            if viewer.document != nil, event.phase.contains(.began) || unphasedWheel { onActivate?(nil) }
            return false
        case .rightMouseDown, .leftMouseDown:
            guard eventHitsViewer(event) else { return false }
            onUserInteraction?()
            secondaryMenu?.cancel()
            secondaryPress = nil
            followPress = nil
            if event.type == .rightMouseDown || event.modifierFlags.contains(.control) {
                onReadingNavigationRequested?()
                discardAnnotationSelection(outside: windowPoint)
                let press = SecondaryPress(event: event, document: viewer.document, location: sourceLocation(at: windowPoint),
                                           follows: !marking && allowsBidirectionalFollow?() == true &&
                                           event.modifierFlags.intersection([.command, .option, .shift]).isEmpty &&
                                           !pendingAnnotationPins.hitPin(atWindowPoint: windowPoint))
                secondaryPress = press
                afterActivation { [weak self, weak press] input in
                    guard let self, let press, secondaryPress === press else { return }
                    press.activeInput = input
                    presentReleasedContextMenu(press)
                }
                return true
            }
            if event.modifierFlags.contains(.command), let location = sourceLocation(at: event.locationInWindow), let onInverse {
                afterActivation { [weak self] input in
                    guard input.isCurrent(), self?.viewer.document === location.document else { return }
                    onInverse(location.page, location.x, location.y)
                }
                return true
            }
            let modifiers = event.modifierFlags.intersection([.option, .command, .shift])
            guard modifiers.isEmpty else { return false }
            if pendingAnnotationPins.hitPin(atWindowPoint: event.locationInWindow) { return false }
            if !marking, allowsBidirectionalFollow?() == true, let point = sourceLocation(at: windowPoint) {
                onReadingNavigationRequested?()
                followPress = (windowPoint, point)
            }
            onActivate?(nil)
            guard canMark else { return false }
            viewer.clearSelection()
            focusReading()
            return annotationOverlay.startSelection(at: event.locationInWindow)
        case .leftMouseDragged:
            if let press = followPress, hypot(windowPoint.x - press.point.x, windowPoint.y - press.point.y) > 4 { followPress = nil }
            if secondaryPress?.event.type == .leftMouseDown { return true }
            guard annotationOverlay.isDragging else { return false }
            annotationOverlay.dragSelection(to: event.locationInWindow)
            return true
        case .rightMouseUp, .leftMouseUp:
            let downType: NSEvent.EventType = event.type == .rightMouseUp ? .rightMouseDown : .leftMouseDown
            if let press = secondaryPress, press.event.type == downType {
                press.released = true
                let start = press.event.locationInWindow
                press.isClick = hypot(windowPoint.x - start.x, windowPoint.y - start.y) <= 4
                presentReleasedContextMenu(press)
                return true
            }
            if event.type == .leftMouseUp, let press = followPress {
                followPress = nil
                if !marking, viewer.document === press.location.document,
                   hypot(windowPoint.x - press.point.x, windowPoint.y - press.point.y) <= 4 {
                    onFollowCaret?(press.location.syncPoint)
                }
            }
            guard event.type == .leftMouseUp, annotationOverlay.isDragging else { return false }
            annotationOverlay.finishSelection(at: event.locationInWindow)
            if marking {
                if let region = annotationOverlay.selectedRegion { captureAnnotation(region) }
                else { onAnnotationError?("请拖动选择一个区域。") }
                annotationOverlay.clearSelection()
            }
            return true
        default:
            return false
        }
    }

    private func eventHitsViewer(_ event: NSEvent) -> Bool {
        eventHitsViewer(at: event.locationInWindow)
    }

    private func eventHitsViewer(at location: NSPoint) -> Bool {
        guard viewer.bounds.contains(viewer.convert(location, from: nil)),
              let content = window?.contentView else { return false }
        let point = content.superview?.convert(location, from: nil) ?? location
        guard let hit = content.hitTest(point), !(hit is NSScroller) else { return false }
        return hit === viewer || hit.isDescendant(of: viewer) || hit === emptyLabel || hit.isDescendant(of: pendingAnnotationPins)
    }

    private func afterActivation(_ action: @escaping ActivatedAction) {
        if let onActivate { onActivate(action) }
        else { action(ActiveInput(isCurrent: { true })) }
    }

    private func presentReleasedContextMenu(_ press: SecondaryPress) {
        guard press.released, let input = press.activeInput else { return }
        secondaryPress = nil
        let point = press.event.locationInWindow
        secondaryMenu = Task { [weak self] in
            guard !Task.isCancelled, input.isCurrent(), let self, viewer.document === press.document,
                  window === press.event.window, !isHiddenOrHasHiddenAncestor, eventHitsViewer(at: point) else { return }
            secondaryMenu = nil
            if press.follows, press.isClick, !marking, let location = press.location { onFollowCaret?(location.syncPoint) }
            makeContextMenu(source: press.location).popUp(positioning: nil, at: viewer.convert(point, from: nil), in: viewer)
        }
    }

    func contextMenu(at windowPoint: NSPoint) -> NSMenu {
        discardAnnotationSelection(outside: windowPoint)
        onActivate?(nil)
        return makeContextMenu(source: sourceLocation(at: windowPoint))
    }

    private func discardAnnotationSelection(outside windowPoint: NSPoint) {
        if let documentView = viewer.documentView, let region = annotationOverlay.selectedRegion,
           !region.contains(documentView.convert(windowPoint, from: nil)) {
            annotationOverlay.clearSelection()
        }
    }

    private func makeContextMenu(source location: SourceLocation?) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let inverse = NSMenuItem(title: "跳转到源码", action: #selector(jumpFromContext(_:)), keyEquivalent: "")
        inverse.target = self
        inverse.representedObject = location
        inverse.isEnabled = location != nil && onInverse != nil
        menu.addItem(inverse)

        AIAnnotationMenuItem.append(to: menu, fallback: "AI 圈点", targets: annotationDestinations?() ?? [],
                                    enabled: canMark && (!marking || annotationOverlay.selectedRegion != nil),
                                    target: self, action: #selector(markFromContext(_:)), selection: viewer.document)
        if marking {
            let finish = NSMenuItem(title: "结束 AI 圈点", action: #selector(endMarkingFromContext), keyEquivalent: "")
            finish.target = self
            menu.addItem(finish)
        }
        appendExport?(menu)
        return menu
    }

    @objc private func jumpFromContext(_ item: NSMenuItem) {
        guard let point = item.representedObject as? SourceLocation, viewer.document === point.document else { return }
        onInverse?(point.page, point.x, point.y)
    }

    @objc private func markFromContext(_ item: NSMenuItem) {
        guard let document = item.representedObject as? PDFDocument, viewer.document === document, canMark else { return }
        let id = (item as? AIAnnotationMenuItem)?.conversationID
        if let id, annotationDestinations?().contains(where: { $0.id == id }) != true { return }
        annotationDestinationID = id
        defer { if !marking { annotationDestinationID = nil } }
        if let region = annotationOverlay.selectedRegion {
            captureAnnotation(region)
            annotationOverlay.clearSelection()
        } else if !marking {
            if let selected = viewer.currentSelection, selected.string?.isEmpty == false, !selected.pages.isEmpty {
                captureTextSelection(selected)
            } else {
                beginAnnotation()
            }
        }
    }

    @objc private func endMarkingFromContext() { endAnnotationMode() }

    private func sourceLocation(at windowPoint: NSPoint) -> SourceLocation? {
        guard let document = viewer.document else { return nil }
        let viewPoint = viewer.convert(windowPoint, from: nil)
        guard let page = viewer.page(for: viewPoint, nearest: false) else { return nil }
        let pagePoint = viewer.convert(viewPoint, to: page)
        guard page.bounds(for: viewer.displayBox).contains(pagePoint) else { return nil }
        return sourceLocation(in: document, page: page, at: pagePoint)
    }

    private func sourceLocation(in document: PDFDocument, page: PDFPage, at pagePoint: NSPoint) -> SourceLocation? {
        let index = document.index(for: page)
        guard (0..<document.pageCount).contains(index) else { return nil }
        let map = cropMap(on: index)
        let source = map?.sourcePoint(for: pagePoint) ?? pagePoint
        let media = map?.sourceMedia ?? page.bounds(for: .mediaBox)
        return SourceLocation(document: document, page: index + 1, x: source.x - media.minX, y: media.maxY - source.y)
    }

    private func captureTextSelection(_ selection: PDFSelection) {
        guard annotationCapture == nil, let data = originalData, let document = viewer.document else { return }
        guard selection.pages.count <= 3 else {
            onAnnotationError?("每个 PDF 区域批注最多跨 3 页。请缩小选区。")
            return
        }
        var anchor = CGRect.null
        let regions: [PDFAnnotationRegion] = selection.pages.flatMap { page -> [PDFAnnotationRegion] in
            let index = document.index(for: page)
            guard (0..<document.pageCount).contains(index) else { return [] }
            let rect = selection.bounds(for: page).intersection(page.bounds(for: viewer.displayBox))
            guard !rect.isEmpty, rect.width >= 2, rect.height >= 2 else { return [] }
            anchor = anchor.union(viewer.convert(rect, from: page))
            return sourceRegions(for: rect, on: index).map { PDFAnnotationRegion(page: index + 1, rect: $0) }
        }
        guard validateAnnotationRegions(regions) else { return }
        setAnnotationAnchor(at: anchor)
        captureAnnotation(data, regions: regions)
    }

    private func captureAnnotation(_ selection: CGRect) {
        guard annotationCapture == nil, let data = originalData,
              let document = viewer.document, let documentView = viewer.documentView else { return }
        let viewRect = viewer.convert(selection, from: documentView)
        let start = CGPoint(x: viewRect.midX, y: viewRect.minY)
        let end = CGPoint(x: viewRect.midX, y: viewRect.maxY)
        guard let startPage = viewer.page(for: start, nearest: true),
              let endPage = viewer.page(for: end, nearest: true) else { return }
        let a = document.index(for: startPage)
        let b = document.index(for: endPage)
        guard (0..<document.pageCount).contains(a), (0..<document.pageCount).contains(b) else { return }
        guard abs(a - b) < 3 else {
            onAnnotationError?("每个 PDF 区域批注最多跨 3 页。请缩小选区。")
            return
        }
        var firstVisible: CGRect?
        let regions: [PDFAnnotationRegion] = (min(a, b)...max(a, b)).flatMap { index -> [PDFAnnotationRegion] in
            guard let page = document.page(at: index) else { return [] }
            let pageBounds = page.bounds(for: viewer.displayBox)
            let visibleRect = viewRect.intersection(viewer.convert(pageBounds, from: page))
            guard !visibleRect.isEmpty, visibleRect.width >= 2, visibleRect.height >= 2 else { return [] }
            let display = viewer.convert(visibleRect, to: page).intersection(pageBounds)
            guard !display.isEmpty else { return [] }
            if firstVisible == nil { firstVisible = visibleRect }
            return sourceRegions(for: display, on: index).map { PDFAnnotationRegion(page: index + 1, rect: $0) }
        }
        guard let firstVisible, validateAnnotationRegions(regions) else { return }
        setAnnotationAnchor(at: firstVisible)
        captureAnnotation(data, regions: regions)
    }

    private func validateAnnotationRegions(_ regions: [PDFAnnotationRegion]) -> Bool {
        guard regions.count <= 16 else {
            onAnnotationError?("选区最多跨 3 页、16 个压缩区块，请缩小范围后重选。")
            return false
        }
        return !regions.isEmpty
    }

    private func setAnnotationAnchor(at region: CGRect) {
        let local = convert(region, from: viewer)
        let viewport = convert(viewer.bounds, from: viewer)
        let width = min(28, viewport.width)
        let height = min(24, viewport.height)
        let x = min(max(local.minX + 4, viewport.minX), viewport.maxX - width)
        let y = min(max(local.maxY - height, viewport.minY), viewport.maxY - height)
        annotationAnchor = CGRect(x: x, y: y, width: width, height: height)
    }

    private func captureAnnotation(_ data: Data, regions: [PDFAnnotationRegion]) {
        capturedDestinationID = annotationDestinationID
        annotationCapture = Task.detached(priority: .userInitiated) { [weak self] in
            let result = Result { try PDFAnnotationRender.capture(data: data, regions: regions) }
            if !Task.isCancelled { await self?.finishAnnotation(result) }
        }
    }

    private func finishAnnotation(_ result: Result<PDFAnnotationRender.Batch, Error>) {
        guard !Task.isCancelled else { return }
        annotationCapture = nil
        switch result {
        case let .success(batch):
            let quotes = batch.regions.map { image in
                AIPDFQuote(page: image.page, x: image.rect.minX, y: image.rect.minY,
                           width: image.rect.width, height: image.rect.height, imageBase64: image.data.base64EncodedString())
            }
            onAnnotateSelection?(quotes, batch.revision)
        case let .failure(error):
            onAnnotationError?(error.localizedDescription)
        }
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

private struct PDFAnnotationRegion: Sendable {
    let page: Int
    let rect: CGRect
}

private enum PDFAnnotationRender {
    struct Image: Sendable {
        let page: Int
        let rect: CGRect
        let data: Data
    }

    struct Batch: Sendable {
        let regions: [Image]
        let revision: String
    }

    private enum Failure: LocalizedError {
        case invalidImage, tooLarge

        var errorDescription: String? {
            switch self {
            case .invalidImage: return "无法生成选区截图。"
            case .tooLarge: return "选区截图超过 8 MB。请缩小选区。"
            }
        }
    }

    static func capture(data: Data, regions: [PDFAnnotationRegion]) throws -> Batch {
        guard let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider) else {
            throw Failure.invalidImage
        }
        var bytes = 0
        let images = try regions.map { region -> Image in
            try Task.checkCancellation()
            guard let page = document.page(at: region.page), let png = render(page, rect: region.rect) else {
                throw Failure.invalidImage
            }
            bytes += png.count
            guard bytes <= 8_000_000 else { throw Failure.tooLarge }
            let media = page.getBoxRect(.mediaBox)
            let box = CGRect(x: region.rect.minX - media.minX, y: media.maxY - region.rect.maxY,
                             width: region.rect.width, height: region.rect.height)
            return Image(page: region.page, rect: box, data: png)
        }
        let hash = SHA256.hash(data: data).map { String(format: "%02X", $0) }.joined()
        return Batch(regions: images, revision: hash)
    }

    private static func render(_ page: CGPDFPage, rect: CGRect) -> Data? {
        let paper = page.getBoxRect(.mediaBox)
        let quarterTurn = page.rotationAngle % 180 != 0
        let orientedPaper = CGRect(x: 0, y: 0, width: quarterTurn ? paper.height : paper.width,
                                   height: quarterTurn ? paper.width : paper.height)
        let transform = page.getDrawingTransform(.mediaBox, rect: orientedPaper, rotate: 0, preserveAspectRatio: true)
        let region = rect.applying(transform).intersection(orientedPaper)
        guard !region.isEmpty, region.width.isFinite, region.height.isFinite else { return nil }
        let scale = min(2, 2400 / max(region.width, region.height), sqrt(4_000_000 / (region.width * region.height)))
        let width = max(1, Int(floor(region.width * scale)))
        let height = max(1, Int(floor(region.height * scale)))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: CGFloat(width) / region.width, y: CGFloat(height) / region.height)
        context.translateBy(x: -region.minX, y: -region.minY)
        context.concatenate(transform)
        context.drawPDFPage(page)
        guard let image = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(data as CFMutableData, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(output, image, nil)
        return CGImageDestinationFinalize(output) ? data as Data : nil
    }
}

@MainActor
private final class PDFAnnotationOverlay: NSView {
    weak var viewer: PDFView?

    private var start: CGPoint?
    private var end: CGPoint?
    private var lastDragLocation: CGPoint?
    private var autoScroll: Timer?
    private(set) var isDragging = false
    private var marking = false

    override var acceptsFirstResponder: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var selection: CGRect? {
        guard let start, let end else { return nil }
        return CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                      width: abs(start.x - end.x), height: abs(start.y - end.y))
    }

    var selectedRegion: CGRect? {
        guard let selection, selection.width >= 2, selection.height >= 2 else { return nil }
        return selection
    }

    func clearSelection() {
        start = nil
        end = nil
        isDragging = false
        lastDragLocation = nil
        stopAutoScroll()
        needsDisplay = true
    }

    func cancelDrag() {
        if isDragging { clearSelection() }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { clearSelection() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if marking { addCursorRect(bounds, cursor: .crosshair) }
    }

    func updateCursor(marking: Bool) {
        self.marking = marking
        window?.invalidateCursorRects(for: self)
        (marking ? NSCursor.crosshair : NSCursor.arrow).set()
    }

    func startSelection(at windowPoint: CGPoint) -> Bool {
        guard let documentView = viewer?.documentView else { return false }
        clearSelection()
        let point = documentView.convert(windowPoint, from: nil)
        start = point
        end = point
        isDragging = true
        return true
    }

    func dragSelection(to windowPoint: CGPoint) {
        lastDragLocation = windowPoint
        updateSelection(at: windowPoint)
        guard selectedRegion != nil, autoScroll == nil else { return }
        // Keep the same timer phase as the drag crosses in and out of the edge band.
        let timer = Timer(timeInterval: 0.04, target: self, selector: #selector(scrollAtEdge), userInfo: nil, repeats: true)
        autoScroll = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func finishSelection(at windowPoint: CGPoint) {
        updateSelection(at: windowPoint)
        isDragging = false
        lastDragLocation = nil
        stopAutoScroll()
        if selectedRegion == nil { clearSelection() }
    }

    func refreshAfterScroll() {
        if let lastDragLocation { updateSelection(at: lastDragLocation) }
        else { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let selection, let viewer, let documentView = viewer.documentView else { return }
        let target = convert(selection, from: documentView)
        for page in viewer.visiblePages {
            let pageRect = convert(viewer.convert(page.bounds(for: viewer.displayBox), from: page), from: viewer)
            let section = target.intersection(pageRect).intersection(bounds)
            guard !section.isEmpty else { continue }
            NSColor.systemOrange.withAlphaComponent(0.20).setFill()
            NSColor.systemOrange.setStroke()
            let path = NSBezierPath(rect: section)
            path.lineWidth = 1.5
            path.fill()
            path.stroke()
        }
    }

    private func updateSelection(at point: CGPoint) {
        guard let start, let documentView = viewer?.documentView else { return }
        let next = documentView.convert(point, from: nil)
        end = CGPoint(x: min(max(next.x, start.x - 1600), start.x + 1600),
                      y: min(max(next.y, start.y - 2400), start.y + 2400))
        needsDisplay = true
    }

    private func scrollDirection(at location: CGPoint, in clip: NSClipView) -> CGFloat {
        let viewport = convert(clip.bounds, from: clip)
        let point = convert(location, from: nil)
        let edge: CGFloat = 32
        if point.y < viewport.minY + edge { return 1 }
        if point.y > viewport.maxY - edge { return -1 }
        return 0
    }

    @objc private func scrollAtEdge() {
        guard isDragging, let point = lastDragLocation, let scroll = viewer?.documentView?.enclosingScrollView else {
            stopAutoScroll()
            return
        }
        let clip = scroll.contentView
        let direction = scrollDirection(at: point, in: clip)
        guard direction != 0 else { return }
        let step = abs(clip.convert(NSSize(width: 0, height: 24), from: self).height)
        let amount = direction * (clip.isFlipped ? step : -step)
        let target = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: amount))
        clip.scroll(to: target.origin)
        scroll.reflectScrolledClipView(clip)
        updateSelection(at: point)
    }

    private func stopAutoScroll() {
        autoScroll?.invalidate()
        autoScroll = nil
    }
}

@MainActor
private final class SourcePDFView: PDFView {
    var contextMenu: ((NSEvent) -> NSMenu?)?
    var preserveViewportBeforeResize: (() -> (() -> Void)?)?
    var willNavigateFromKeyboard: (() -> Void)?
    var didScrollFromKeyboard: ((Bool) -> Void)?

    // PDFKit can render page tiles on worker threads.
    private let darkPaper = OSAllocatedUnfairLock(initialState: false)
    private static let paper = SIMD3<Double>(44, 37, 37) / 255
    private static let ink = SIMD3<Double>(216, 204, 200) / 255
    private static let darkGain = (ink - paper) / (1 - paper)

    func setDarkPaper(_ enabled: Bool) {
        let changed = darkPaper.withLock { current in
            guard current != enabled else { return false }
            current = enabled
            return true
        }
        if changed, documentView != nil { invalidatePaper(in: self) }
    }

    private func invalidatePaper(in view: NSView) {
        view.needsDisplay = true
        view.layer?.setNeedsDisplay()
        for child in view.subviews { invalidatePaper(in: child) }
    }

    override func draw(_ page: PDFPage, to context: CGContext) {
        let dark = darkPaper.withLock { $0 }
        super.draw(page, to: context)
        guard dark else { return }
        let tile = context.boundingBoxOfClipPath
        guard !tile.isEmpty, !tile.isInfinite else { return }

        // Apply the preview palette in PDFKit's tile, without compositing the entire document.
        context.saveGState()
        defer { context.restoreGState() }
        context.setBlendMode(.difference)
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(tile)
        let gain = Self.darkGain
        context.setBlendMode(.multiply)
        context.setFillColor(red: CGFloat(gain.x), green: CGFloat(gain.y), blue: CGFloat(gain.z), alpha: 1)
        context.fill(tile)
        let paper = Self.paper
        context.setBlendMode(.screen)
        context.setFillColor(red: CGFloat(paper.x), green: CGFloat(paper.y), blue: CGFloat(paper.z), alpha: 1)
        context.fill(tile)
    }

    private enum ReadingKey {
        case line(vertical: Bool, trailing: Bool)
        case page(trailing: Bool)
        case edge(vertical: Bool, trailing: Bool)

        var claimsManualReading: Bool {
            if case .line(false, _) = self { return false }
            return true
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? { contextMenu?(event) }

    override func keyDown(with event: NSEvent) {
        guard let key = readingKey(for: event), let scroll = documentView?.enclosingScrollView else {
            super.keyDown(with: event)
            return
        }
        let clip = scroll.contentView
        let origin = clip.bounds.origin
        willNavigateFromKeyboard?()
        switch key {
        case let .line(vertical, trailing):
            scrollByReadingStep(in: scroll, vertical: vertical, trailing: trailing)
        case let .page(trailing):
            scrollByReadingStep(in: scroll, vertical: true, trailing: trailing, fullPage: true)
        case let .edge(vertical, trailing):
            scrollToReadingEdge(in: scroll, vertical: vertical, trailing: trailing)
        }
        if movedFrom(origin, to: clip.bounds.origin) { didScrollFromKeyboard?(key.claimsManualReading) }
    }

    private func readingKey(for event: NSEvent) -> ReadingKey? {
        guard let responder = window?.firstResponder as? NSView,
              responder === self || responder.isDescendant(of: self),
              !(responder is NSText), !(responder is NSControl) else { return nil }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        // AppKit may mark ordinary arrows as function keys. Use the logical key after Fn translation.
        let code: UInt16 = switch event.charactersIgnoringModifiers {
        case "\u{f729}": 115 // Home
        case "\u{f72b}": 119 // End
        case "\u{f72c}": 116 // Page Up
        case "\u{f72d}": 121 // Page Down
        default: event.keyCode
        }
        if code == 115 || code == 119 {
            guard modifiers.isEmpty || modifiers == .control else { return nil }
            return .edge(vertical: modifiers == .control, trailing: code == 119)
        }
        guard modifiers.isEmpty else { return nil }
        switch code {
        case 116: return .page(trailing: false)
        case 121: return .page(trailing: true)
        case 123: return .line(vertical: false, trailing: false)
        case 124: return .line(vertical: false, trailing: true)
        case 125: return .line(vertical: true, trailing: true)
        case 126: return .line(vertical: true, trailing: false)
        default:
            return nil
        }
    }

    private func scrollByReadingStep(in scroll: NSScrollView, vertical: Bool, trailing: Bool, fullPage: Bool = false) {
        let clip = scroll.contentView
        let bounds = clip.bounds
        let direction: CGFloat = trailing ? 1 : -1
        let line = clip.convert(NSSize(width: 16, height: 16), from: self)
        let dx = vertical ? 0 : abs(line.width) * direction
        let dy = vertical ? (fullPage ? bounds.height : abs(line.height)) * (clip.isFlipped ? direction : -direction) : 0
        scrollReadingClip(in: scroll, toward: bounds.offsetBy(dx: dx, dy: dy), vertical: vertical)
    }

    private func scrollToReadingEdge(in scroll: NSScrollView, vertical: Bool, trailing: Bool) {
        let clip = scroll.contentView
        let bounds = clip.bounds
        let canvas = clip.documentRect
        let insets = scroll.contentInsets
        let direction: CGFloat = trailing ? 1 : -1
        let proposal: NSRect
        if vertical {
            let extent = canvas.height + bounds.height + abs(insets.top) + abs(insets.bottom)
            proposal = bounds.offsetBy(dx: 0, dy: (clip.isFlipped ? direction : -direction) * extent)
        } else {
            let extent = canvas.width + bounds.width + abs(insets.left) + abs(insets.right)
            proposal = bounds.offsetBy(dx: direction * extent, dy: 0)
        }
        let edgePage = vertical ? document.flatMap { $0.page(at: trailing ? $0.pageCount - 1 : 0) } : nil
        scrollReadingClip(in: scroll, toward: proposal, vertical: vertical, preferredPage: edgePage)
    }

    private func scrollReadingClip(in scroll: NSScrollView, toward proposal: NSRect, vertical: Bool, preferredPage: PDFPage? = nil) {
        let clip = scroll.contentView
        let bounds = clip.bounds
        let proposed = clip.constrainBoundsRect(proposal).origin
        let target = vertical ? NSPoint(x: bounds.minX, y: proposed.y) : NSPoint(x: proposed.x, y: bounds.minY)
        guard movedFrom(bounds.origin, to: target) else { return }
        if vertical {
            let center = NSPoint(x: bounds.midX, y: target.y + bounds.height / 2)
            let destination = preferredPage ?? page(for: convert(center, from: clip), nearest: true)
            // Refresh PDFKit's page state, then put the clip at the exact requested reading position.
            if let destination, currentPage !== destination { go(to: destination) }
        }
        clip.scroll(to: target)
        scroll.reflectScrolledClipView(clip)
    }

    private func movedFrom(_ origin: NSPoint, to point: NSPoint) -> Bool {
        abs(origin.x - point.x) > 0.001 || abs(origin.y - point.y) > 0.001
    }

    override func setFrameSize(_ newSize: NSSize) {
        let reanchor = newSize != frame.size ? preserveViewportBeforeResize?() : nil
        super.setFrameSize(newSize)
        reanchor?()
    }
}
