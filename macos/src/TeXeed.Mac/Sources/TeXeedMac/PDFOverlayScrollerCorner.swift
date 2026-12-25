import AppKit

/// Leave each AppKit overlay scroller its own lane without narrowing the paper viewport.
@MainActor
final class PDFOverlayScrollerCorner: NSObject {
    private struct Adjustment {
        let native: CGRect
        let shortened: CGRect
    }

    private struct Rail {
        weak var view: NSScroller?
        let postedFrames: Bool
        var adjustment: Adjustment?
    }

    private weak var scroll: NSScrollView?
    private var vertical: Rail?
    private var horizontal: Rail?
    private var adjusting = false
    private var scheduled = false

    func update(in scroll: NSScrollView) {
        if self.scroll !== scroll { detach() }
        self.scroll = scroll
        if vertical?.view !== scroll.verticalScroller {
            stopObserving(vertical, restore: false)
            vertical = observe(scroll.verticalScroller)
        }
        if horizontal?.view !== scroll.horizontalScroller {
            stopObserving(horizontal, restore: false)
            horizontal = observe(scroll.horizontalScroller)
        }
        scheduleAlignment()
    }

    func detach() {
        let returnsFrames = scroll?.scrollerStyle == .overlay
        stopObserving(vertical, restore: returnsFrames)
        stopObserving(horizontal, restore: returnsFrames)
        vertical = nil
        horizontal = nil
        scroll = nil
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func observe(_ view: NSScroller?) -> Rail? {
        guard let view else { return nil }
        let old = view.postsFrameChangedNotifications
        view.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(frameChanged),
                                               name: NSView.frameDidChangeNotification, object: view)
        return .init(view: view, postedFrames: old, adjustment: nil)
    }

    private func stopObserving(_ rail: Rail?, restore: Bool) {
        guard let rail, let view = rail.view else { return }
        NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: view)
        view.postsFrameChangedNotifications = rail.postedFrames
        if restore, let change = rail.adjustment, view.frame == change.shortened { view.frame = change.native }
    }

    @objc private func frameChanged() { scheduleAlignment() }

    private func scheduleAlignment() {
        guard !adjusting, !scheduled else { return }
        scheduled = true
        // PDFKit may tile more than once while restoring its insets or switching
        // styles. Observe the final pair rather than mutating AppKit's first pass.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.scheduled = false
            self.align()
        }
    }

    private func align() {
        guard !adjusting, let scroll, let v = vertical?.view, let h = horizontal?.view else { return }
        adjusting = true
        defer { adjusting = false }
        guard scroll.scrollerStyle == .overlay else {
            // Native legacy bars already make room for their corner.
            vertical?.adjustment = nil
            horizontal?.adjustment = nil
            return
        }
        let previousV = vertical?.adjustment
        let previousH = horizontal?.adjustment
        guard v.isEnabled, h.isEnabled, !v.isHidden, !h.isHidden,
              !v.frame.isEmpty, !h.frame.isEmpty,
              scroll.bounds.intersects(v.frame), scroll.bounds.intersects(h.frame) else {
            vertical?.adjustment = restored(v, previousV)
            horizontal?.adjustment = restored(h, previousH)
            return
        }

        // AppKit may restore either raw frame while tiling. Work on its long
        // axis independently of whatever length the other lane currently has.
        let vFrame = previousV?.shortened == v.frame ? previousV?.native ?? v.frame : v.frame
        let hFrame = previousH?.shortened == h.frame ? previousH?.native ?? h.frame : h.frame
        vertical?.adjustment = apply(trim(vFrame, beside: hFrame, vertical: true), to: v, previous: previousV)
        horizontal?.adjustment = apply(trim(hFrame, beside: vFrame, vertical: false), to: h, previous: previousH)
    }

    private func trim(_ frame: CGRect, beside other: CGRect, vertical: Bool) -> CGRect {
        let start = vertical ? frame.minY : frame.minX
        let end = vertical ? frame.maxY : frame.maxX
        let blockedStart = vertical ? other.minY : other.minX
        let blockedEnd = vertical ? other.maxY : other.maxX
        guard min(end, blockedEnd) > max(start, blockedStart) else { return frame }
        var rect = frame
        if blockedStart + blockedEnd >= start + end {
            let length = max(1, blockedStart - start)
            if vertical { rect.size.height = length } else { rect.size.width = length }
        } else {
            let next = min(end - 1, blockedEnd)
            if vertical { rect.origin.y = next; rect.size.height = end - next }
            else { rect.origin.x = next; rect.size.width = end - next }
        }
        return rect
    }

    private func apply(_ rect: CGRect, to rail: NSScroller, previous: Adjustment?) -> Adjustment? {
        let current = rail.frame
        if current == rect { return previous?.shortened == current ? previous : nil }
        rail.frame = rect
        return .init(native: previous?.shortened == current ? previous?.native ?? current : current, shortened: rect)
    }

    private func restored(_ rail: NSScroller, _ previous: Adjustment?) -> Adjustment? {
        if let previous, rail.frame == previous.shortened { rail.frame = previous.native }
        return nil
    }
}
