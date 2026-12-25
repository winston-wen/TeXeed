import AppKit
import CryptoKit
import PDFKit

struct PDFPendingAnnotation: Equatable {
    let id: String
    let number: Int
    let revision: String
    let region: AIPDFPosition
}

@MainActor final class PDFPendingAnnotationPins: NSView {
    weak var viewer: PDFView?
    var projectPoint: ((AIPDFPosition) -> (PDFPage, NSPoint)?)?
    var onEdit: ((String, NSView) -> Void)?
    var isMarking = false
    private var palette = Palette(dark: true)
    private var targets: [PDFPendingAnnotation] = []
    private var buttons: [String: ActionButton] = [:]
    private var sourceBytes: Data?
    private var revision: String?
    private var revisionTask: Task<Void, Never>?
    private weak var observedClip: NSClipView?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { nil }

    deinit { revisionTask?.cancel() }

    func setTargets(_ next: [PDFPendingAnnotation]) {
        guard targets != next else { return }
        targets = next
        if targets.isEmpty { clearButtons() }
        refreshRevision()
        needsLayout = true
    }

    func setSource(_ data: Data?) {
        sourceBytes = data
        revision = nil
        revisionTask?.cancel()
        revisionTask = nil
        clearButtons()
        refreshRevision()
    }

    func applyPalette(dark: Bool) {
        guard palette.dark != dark else { return }
        palette = Palette(dark: dark)
        needsLayout = true
    }

    func refreshPlacement() {
        guard revision != nil, !targets.isEmpty else { return }
        needsLayout = true
    }

    func hitPin(atWindowPoint point: NSPoint) -> Bool {
        guard !buttons.isEmpty, let superview else { return false }
        return hitTest(superview.convert(point, from: nil)) != nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isMarking, !buttons.isEmpty, let hit = super.hitTest(point), hit !== self else { return nil }
        return hit
    }

    override func layout() {
        super.layout()
        guard let revision, !targets.isEmpty, let viewer, !isHiddenOrHasHiddenAncestor else {
            clearButtons()
            return
        }
        let matching = targets.filter { $0.revision.caseInsensitiveCompare(revision) == .orderedSame }
        guard !matching.isEmpty, let clip = viewer.documentView?.enclosingScrollView?.contentView else {
            clearButtons()
            return
        }
        observe(clip)
        let viewport = convert(clip.bounds, from: clip).intersection(bounds)
        var occupied: [NSRect] = []
        var visible = Set<String>()
        let pinWidth: CGFloat = 28
        let pinHeight: CGFloat = 24
        if viewport.width >= pinWidth + 2 && viewport.height >= pinHeight {
            for pin in matching {
                guard let (page, original) = projectPoint?(pin.region) else { continue }
                let point = convert(viewer.convert(original, from: page), from: viewer)
                guard point.x >= viewport.minX, point.x <= viewport.maxX,
                      point.y > viewport.minY, point.y <= viewport.maxY + pinHeight else { continue }
                let left = min(max(point.x + 4, viewport.minX), viewport.maxX - pinWidth - 2)
                let top = min(point.y, viewport.maxY)
                var frame = NSRect(x: left, y: top - pinHeight, width: pinWidth, height: pinHeight)
                while occupied.contains(where: { $0.intersects(frame) }) {
                    if frame.maxX + 30 <= viewport.maxX { frame.origin.x += 30 }
                    else { frame.origin = NSPoint(x: left, y: frame.minY - 26) }
                }
                guard frame.intersects(viewport) else { continue }
                occupied.append(frame)
                visible.insert(pin.id)
                let button = buttons[pin.id] ?? addButton(pin.id)
                button.setAnnotationNumber(pin.number, palette: palette)
                if button.frame != frame { button.frame = frame }
            }
        }
        removeButtons(except: visible)
    }

    override func viewDidHide() {
        super.viewDidHide()
        clearButtons()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        refreshPlacement()
    }

    private func refreshRevision() {
        guard !targets.isEmpty, revision == nil, revisionTask == nil, let sourceBytes else { return }
        // Hash only while a pending PDF annotation needs matching, and off the UI thread.
        revisionTask = Task.detached { [weak self] in
            let hash = SHA256.hash(data: sourceBytes).map { String(format: "%02X", $0) }.joined()
            guard !Task.isCancelled else { return }
            await self?.acceptRevision(hash)
        }
    }

    private func acceptRevision(_ hash: String) {
        guard !Task.isCancelled else { return }
        revisionTask = nil
        revision = hash
        refreshPlacement()
    }

    private func addButton(_ id: String) -> ActionButton {
        let button = ActionButton("") {}
        button.setAccessibilityIdentifier("TeXeed.AIPDFAnnotation.\(id)")
        button.wantsLayer = true
        button.layer?.cornerRadius = 10
        button.fire = { [weak self, weak button] in
            if let button { self?.onEdit?(id, button) }
        }
        addSubview(button)
        buttons[id] = button
        return button
    }

    private func removeButtons(except kept: Set<String>) {
        for id in buttons.keys where !kept.contains(id) {
            buttons.removeValue(forKey: id)?.removeFromSuperview()
        }
    }

    private func clearButtons() {
        observe(nil)
        removeButtons(except: [])
    }

    private func observe(_ clip: NSClipView?) {
        guard clip !== observedClip else { return }
        let center = NotificationCenter.default
        if let observedClip {
            center.removeObserver(self, name: NSView.boundsDidChangeNotification, object: observedClip)
        }
        observedClip = clip
        if let clip {
            clip.postsBoundsChangedNotifications = true
            center.addObserver(self, selector: #selector(viewportChanged), name: NSView.boundsDidChangeNotification, object: clip)
        }
    }

    @objc private func viewportChanged() { refreshPlacement() }
}
