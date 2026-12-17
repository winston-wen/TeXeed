import AppKit

/// Keep one TextKit document for editing, hit testing, selections and undo.
/// Only paired fences use an unwrapped line fragment with its own horizontal origin.
final class MarkdownTextContainer: NSTextContainer {
    var codeFrames: [MarkdownCodeLayout.Frame] = []

    override var isSimpleRectangularTextContainer: Bool { codeFrames.isEmpty }

    override func lineFragmentRect(forProposedRect proposedRect: NSRect, at characterIndex: Int,
                                   writingDirection baseWritingDirection: NSWritingDirection,
                                   remaining remainingRect: NSRectPointer?) -> NSRect {
        var rect = super.lineFragmentRect(forProposedRect: proposedRect, at: characterIndex,
                                          writingDirection: baseWritingDirection, remaining: remainingRect)
        if let frame = MarkdownCodeLayout.frame(at: characterIndex, in: codeFrames) {
            let scroll = characterIndex == frame.last ? 0 : frame.offset
            rect.origin.x += frame.inset + frame.gutter - scroll
            rect.size.width = max(rect.width, 1_000_000)
            remainingRect?.pointee = .zero
        }
        return rect
    }
}

@MainActor final class MarkdownCodeLayout {
    final class Frame {
        var range: NSRange
        private let starts: [Int]
        var count: Int { starts.count }
        func row(_ index: Int) -> Int { range.location + starts[index] }
        var last: Int { row(count - 1) }
        let gutter: CGFloat
        var inset: CGFloat = 0
        var margin: MarkdownTextPresentation.BlockMargin?
        let continuation: String
        private let prefixes: [Int]
        func codeStart(_ line: Int) -> Int { row(line) + (prefixes.isEmpty ? 0 : prefixes[line]) }
        func prefix(_ line: Int) -> NSRange { NSRange(location: row(line), length: codeStart(line) - row(line)) }

        // The physical text retains every marker, including optional spaces after >.
        func visibleText(_ source: NSString, in selection: NSRange) -> String {
            guard !prefixes.isEmpty else { return source.substring(with: selection) }
            var result = "", cursor = selection.location
            for i in starts.indices {
                if row(i) >= NSMaxRange(selection) { break }
                let cut = NSIntersectionRange(prefix(i), selection)
                if cut.length == 0 { continue }
                result += source.substring(with: NSRange(location: cursor, length: cut.location - cursor))
                cursor = NSMaxRange(cut)
            }
            return result + source.substring(with: NSRange(location: cursor, length: NSMaxRange(selection) - cursor))
        }

        func hiddenPrefix(at offset: Int) -> NSRange? {
            guard !prefixes.isEmpty else { return nil }
            var lo = 0, hi = count
            while lo < hi {
                let mid = (lo + hi) / 2
                if row(mid) <= offset { lo = mid + 1 } else { hi = mid }
            }
            guard lo > 0, codeStart(lo - 1) >= offset else { return nil }
            return prefix(lo - 1)
        }
        var offset: CGFloat = 0
        var contentWidth: CGFloat?
        var changed = false
        let language: String?
        let syntax: MarkdownCodeSyntax?
        var tokens: [MarkdownCodeSyntax.Run]?
        var painted = IndexSet()
        var worker: Task<[MarkdownCodeSyntax.Run], Never>?
        deinit { worker?.cancel() }

        init(range: NSRange, source: NSString, font: NSFont, language: String?, opening: Int) {
            self.language = language
            self.syntax = MarkdownCodeSyntax(label: language)
            self.range = range
            var starts = [0]
            var index = range.location
            while index < NSMaxRange(range) {
                source.getLineStart(nil, end: &index, contentsEnd: nil, for: NSRange(location: index, length: 0))
                if index < NSMaxRange(range) { starts.append(index - range.location) }
            }
            self.starts = starts
            if opening > range.location {
                let lead = source.substring(with: NSRange(location: range.location, length: opening - range.location))
                let follow = MarkdownEditing.fenceContinuation(lead)
                continuation = follow
                prefixes = starts.map { offset in
                    offset == 0 ? lead.utf16.count : MarkdownEditing.fenceCut(source, at: range.location + offset, prefix: follow)
                }
            } else {
                continuation = ""
                prefixes = []
            }
            let digits = max(2, String(max(0, starts.count - 2)).count)
            gutter = 14 + ceil(("0" as NSString).size(withAttributes: [.font: font]).width * CGFloat(digits)) + 12
        }
    }

    private unowned let view: NSTextView
    private let manager: NSLayoutManager
    private let container: NSTextContainer
    private(set) var frames: [Frame] = []
    private var font: NSFont
    private var palette = Palette(dark: false)
    private var drag: (frame: Frame, anchor: CGFloat, start: CGFloat)?
    private var padding: CGFloat { container.lineFragmentPadding }
    private var width: CGFloat { max(20, container.size.width - padding * 2) }

    init(_ view: NSTextView, manager: NSLayoutManager, container: NSTextContainer, font: NSFont) {
        self.view = view
        self.manager = manager
        self.container = container
        self.font = font
    }

    func update(_ blocks: [MarkdownEditorLayout.Block], source: NSString, font: NSFont, dark: Bool) {
        palette = Palette(dark: dark)
        let old = frames
        let changedFont = self.font != font
        self.font = font
        var next = [Frame]()
        for block in blocks where block.kind == .code && block.level > 0 && NSMaxRange(block.range) <= source.length {
            let index = next.count
            let previous = index < old.count ? old[index] : nil
            let language = block.value?.lowercased()
            let first = source.lineRange(for: NSRange(location: block.start, length: 0)).location
            let physical = NSRange(location: first, length: NSMaxRange(block.range) - first)
            if !changedFont, let previous, !previous.changed, previous.range == physical,
               previous.codeStart(0) == block.start, previous.language == language {
                next.append(previous)
            } else {
                let frame = Frame(range: physical, source: source, font: font, language: language, opening: block.start)
                if let previous, previous.range.location == first { frame.offset = previous.offset }
                if frame.count > 1 { next.append(frame) }
            }
        }
        if let drag, !next.contains(where: { $0 === drag.frame }) { self.drag = nil }
        frames = next
        (container as? MarkdownTextContainer)?.codeFrames = next
    }

    func edited(_ range: NSRange, delta: Int) {
        let oldEnd = NSMaxRange(range) - delta
        for frame in frames {
            if frame.range.location >= oldEnd {
                frame.range.location += delta
                continue
            }
            if NSMaxRange(frame.range) <= range.location { continue }
            frame.contentWidth = nil
            frame.changed = true
        }
    }

    nonisolated static func frame(at index: Int, in frames: [Frame]) -> Frame? {
        var low = 0, high = frames.count
        while low < high {
            let middle = (low + high) / 2
            if frames[middle].range.location <= index { low = middle + 1 } else { high = middle }
        }
        guard low > 0, NSLocationInRange(index, frames[low - 1].range) else { return nil }
        return frames[low - 1]
    }

    func bounds(_ frame: Frame) -> NSRect {
        let origin = view.textContainerOrigin
        let first = manager.glyphIndexForCharacter(at: frame.codeStart(0))
        let last = manager.glyphIndexForCharacter(at: frame.codeStart(frame.count - 1))
        let top = manager.lineFragmentRect(forGlyphAt: first, effectiveRange: nil).minY
        let bottom = manager.lineFragmentRect(forGlyphAt: last, effectiveRange: nil).maxY
        return NSRect(x: origin.x + padding + frame.inset, y: origin.y + top, width: width - frame.inset, height: bottom - top)
    }

    func visible(_ rect: NSRect) -> [Frame] {
        guard !frames.isEmpty else { return [] }
        let origin = view.textContainerOrigin
        let area = rect.offsetBy(dx: -origin.x, dy: -origin.y).insetBy(dx: 0, dy: -12)
        let glyphs = manager.glyphRange(forBoundingRect: area, in: container)
        let chars = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        var low = 0, high = frames.count
        while low < high {
            let middle = (low + high) / 2
            if NSMaxRange(frames[middle].range) <= chars.location { low = middle + 1 } else { high = middle }
        }
        return Array(frames[low...].prefix { $0.range.location < NSMaxRange(chars) })
    }

    private func limit(_ frame: Frame) -> CGFloat {
        if frame.contentWidth == nil {
            var maximum: CGFloat = 0
            let glyphs = manager.glyphRange(forCharacterRange: frame.range, actualCharacterRange: nil)
            manager.enumerateLineFragments(forGlyphRange: glyphs) { line, used, _, _, _ in
                maximum = max(maximum, used.maxX - line.minX)
            }
            frame.contentWidth = ceil(maximum)
        }
        return max(0, (frame.contentWidth ?? 0) + frame.inset + frame.gutter + 14 - width)
    }

    private func slider(_ frame: Frame, _ box: NSRect) -> (track: NSRect, thumb: NSRect)? {
        let maximum = limit(frame)
        let available = box.width - frame.gutter - 14
        guard maximum > 0, available > 72 else { return nil }
        let track = NSRect(x: box.minX + frame.gutter + 42, y: box.maxY - manager.defaultLineHeight(for: font) / 2 - 3.5,
                           width: available - 42, height: 7)
        let length = max(22, track.width * available / (available + maximum))
        let thumb = NSRect(x: track.minX + (track.width - length) * min(1, frame.offset / maximum),
                           y: track.minY, width: length, height: 7)
        return (track, thumb)
    }

    func resetColors(in extent: NSRange) {
        // The typography pass removes temporary ink even on unchanged fences.
        for frame in frames where NSIntersectionRange(frame.range, extent).length > 0 {
            frame.painted.removeAll()
        }
    }

    // Temporary ink leaves paragraph metrics, the source and the undo manager untouched.
    func prepareColors(_ rect: NSRect) {
        guard !frames.isEmpty, let source = manager.textStorage?.mutableString else { return }
        let active = visible(rect)
        guard !active.isEmpty else { return }
        let origin = view.textContainerOrigin
        let area = rect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = manager.glyphRange(forBoundingRect: area, in: container)
        let characters = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        for frame in active {
            guard let syntax = frame.syntax, frame.count > 2, frame.last <= source.length else { continue }
            let start = frame.row(1)
            let body = NSRange(location: start, length: frame.last - start)
            let clip = NSIntersectionRange(body, characters)
            guard clip.length > 0 else { continue }
            let local = (clip.location - start)..<(NSMaxRange(clip) - start)
            if frame.painted.contains(integersIn: local) { continue }
            if frame.tokens == nil {
                guard frame.worker == nil else { continue }
                let text: String
                if frame.continuation.isEmpty { text = source.substring(with: body) }
                else {
                    let masked = NSMutableString(string: source.substring(with: body))
                    for i in 1..<(frame.count - 1) {
                        let cut = frame.prefix(i)
                        masked.replaceCharacters(in: NSRange(location: cut.location - start, length: cut.length),
                                                 with: String(repeating: " ", count: cut.length))
                    }
                    text = masked as String
                }
                if body.length > 8192 {
                    let worker = Task.detached(priority: .userInitiated) { syntax.scan(text) }
                    frame.worker = worker
                    Task { [weak self, weak frame] in
                        let runs = await worker.value
                        guard let self, let frame, !worker.isCancelled, self.frames.contains(where: { $0 === frame }) else { return }
                        frame.tokens = runs
                        frame.worker = nil
                        self.view.needsDisplay = true
                    }
                    continue
                }
                frame.tokens = syntax.scan(text)
            }
            guard let tokens = frame.tokens else { continue }
            let ink = palette.dark ? MarkdownCodeInk.dark : MarkdownCodeInk.light
            var lo = 0, hi = tokens.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if NSMaxRange(tokens[mid].range) <= local.lowerBound { lo = mid + 1 } else { hi = mid }
            }
            for token in tokens[lo...] {
                if token.range.location >= local.upperBound { break }
                let range = NSRange(location: start + token.range.location, length: token.range.length)
                manager.addTemporaryAttribute(.foregroundColor, value: ink.colors[token.kind]!, forCharacterRange: range)
            }
            frame.painted.insert(integersIn: local)
        }
    }

    func background(_ rect: NSRect) {
        for frame in visible(rect) {
            var box = bounds(frame)
            // Draw padding in the adjoining separator, leaving the line coordinates unchanged.
            if let source = manager.textStorage?.mutableString {
                func blank(_ index: Int) -> Bool {
                    guard index >= 0 && index < source.length else { return false }
                    var start = 0, end = 0
                    source.getLineStart(&start, end: nil, contentsEnd: &end, for: NSRange(location: index, length: 0))
                    return start == end
                }
                let following = NSMaxRange(source.lineRange(for: frame.range))
                if blank(frame.range.location - 1) { box.origin.y -= 7; box.size.height += 7 }
                if blank(following) { box.size.height += 7 }
            }
            palette.panel.setFill()
            NSBezierPath(roundedRect: box, xRadius: 9, yRadius: 9).fill()
        }
    }

    func clip(_ rect: NSRect) {
        let active = visible(rect)
        guard !active.isEmpty else { return }
        let path = NSBezierPath(rect: view.bounds)
        path.windingRule = .evenOdd
        for frame in active {
            let box = bounds(frame)
            path.appendRect(NSRect(x: 0, y: box.minY, width: box.minX + frame.gutter - 1, height: box.height))
            path.appendRect(NSRect(x: box.maxX - 13, y: box.minY, width: view.bounds.width - box.maxX + 13, height: box.height))
        }
        path.addClip()
    }

    func foreground(_ rect: NSRect) {
        for frame in visible(rect) {
            let box = bounds(frame)
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: palette.muted]
            let origin = view.textContainerOrigin
            let glyphs = manager.glyphRange(forBoundingRect: rect.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
            let visible = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            let right = box.minX + frame.gutter - 12
            palette.guide.setFill()
            NSRect(x: right + 6, y: box.minY + 5, width: 1, height: max(0, box.height - 10)).fill()
            var low = 1, high = frame.count - 1
            while low < high {
                let middle = (low + high) / 2
                if frame.row(middle) < visible.location { low = middle + 1 } else { high = middle }
            }
            for i in low..<(frame.count - 1) {
                let offset = frame.codeStart(i)
                if offset >= NSMaxRange(visible) { break }
                if offset < visible.location { continue }
                let glyph = manager.glyphIndexForCharacter(at: offset)
                let line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                let text = String(i) as NSString
                let x = right - text.size(withAttributes: attributes).width
                let baseline = line.minY + manager.location(forGlyphAt: glyph).y
                text.draw(at: NSPoint(x: x, y: origin.y + baseline - manager.defaultBaselineOffset(for: font)), withAttributes: attributes)
            }
            if let (track, thumb) = slider(frame, box) {
                palette.guide.setFill()
                NSBezierPath(roundedRect: track, xRadius: 3.5, yRadius: 3.5).fill()
                palette.muted.withAlphaComponent(drag?.frame === frame ? 0.9 : 0.55).setFill()
                NSBezierPath(roundedRect: thumb, xRadius: 3.5, yRadius: 3.5).fill()
            }
        }
    }

    private func scroll(_ frame: Frame, to value: CGFloat) {
        let next = min(limit(frame), max(0, value))
        guard frame.offset != next else { return }
        frame.offset = next
        manager.invalidateLayout(forCharacterRange: frame.range, actualCharacterRange: nil)
        view.setNeedsDisplay(bounds(frame), avoidAdditionalLayout: true)
    }

    func frame(at point: NSPoint) -> Frame? {
        visible(view.visibleRect).first { bounds($0).contains(point) }
    }

    func frame(containing selection: NSRange) -> Frame? {
        let offset = selection.location
        let target = Self.frame(at: offset, in: frames) ?? (offset > 0 ? Self.frame(at: offset - 1, in: frames) : nil)
        guard let target, NSMaxRange(selection) <= NSMaxRange(target.range) else { return nil }
        return target
    }

    func autoScroll(at point: NSPoint) -> ReadingAutoScroll.Horizontal? {
        guard !frames.isEmpty, let frame = frame(at: point), limit(frame) > 0.5 else { return nil }
        return .init(destination: { [weak self, weak frame] dx in
            guard let self, let frame else { return nil }
            let x = min(limit(frame), max(0, frame.offset + dx))
            return abs(x - frame.offset) > 0.001 ? x : nil
        }, scrollTo: { [weak self, weak frame] x in
            guard let frame else { return }
            self?.scroll(frame, to: x)
        })
    }

    func pan(at point: NSPoint) -> ((CGFloat) -> Void)? {
        guard !frames.isEmpty, let frame = frame(at: point) else { return nil }
        return { [weak self, weak frame] dx in
            guard let self, let frame, frames.contains(where: { $0 === frame }) else { return }
            scroll(frame, to: frame.offset + dx)
        }
    }

    func wheel(at point: NSPoint, delta: CGFloat) -> Bool {
        guard delta != 0, let frame = visible(view.visibleRect).first(where: { bounds($0).contains(point) }),
              limit(frame) > 0 else { return false }
        scroll(frame, to: frame.offset - delta)
        return true
    }

    func beginDrag(at point: NSPoint) -> Bool {
        for frame in visible(view.visibleRect) {
            guard let (track, thumb) = slider(frame, bounds(frame)), track.insetBy(dx: 0, dy: -3).contains(point) else { continue }
            if !thumb.contains(point) {
                scroll(frame, to: (point.x - track.minX - thumb.width / 2) * limit(frame) / (track.width - thumb.width))
            }
            drag = (frame, point.x, frame.offset)
            return true
        }
        return false
    }

    func drag(to point: NSPoint, finished: Bool) -> Bool {
        guard let drag else { return false }
        if let (track, thumb) = slider(drag.frame, bounds(drag.frame)) {
            scroll(drag.frame, to: drag.start + (point.x - drag.anchor) * limit(drag.frame) / (track.width - thumb.width))
        }
        if finished { self.drag = nil; view.setNeedsDisplay(bounds(drag.frame), avoidAdditionalLayout: true) }
        return true
    }

    func reveal(_ caret: Int) {
        guard caret >= 0, let frame = Self.frame(at: caret, in: frames), let storage = manager.textStorage,
              caret < storage.length else { return }
        if frame.offset > limit(frame) { scroll(frame, to: limit(frame)) }
        guard limit(frame) > 0 else { return }
        if caret >= frame.last { scroll(frame, to: 0); return }
        let glyph = manager.glyphIndexForCharacter(at: caret)
        let x = manager.location(forGlyphAt: glyph).x - padding
        let room = width - frame.inset - frame.gutter - 14
        if x < frame.offset { scroll(frame, to: x) }
        else if x > frame.offset + room - 2 { scroll(frame, to: x - room + 2) }
    }
}
