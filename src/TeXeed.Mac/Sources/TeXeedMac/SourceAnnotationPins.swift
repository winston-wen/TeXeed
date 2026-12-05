import AppKit
import CryptoKit

struct SourceAnnotationTarget: Equatable {
    let id: String
    let number: Int
    let path: String
    let quote: AISourceQuote

    static func resolve(_ id: String, number: Int, sources: [AISourceQuote], root: String) -> Self? {
        guard let quote = sources.first, quote.offset >= 0 else { return nil }
        let file = quote.file.replacingOccurrences(of: "\\", with: "/")
        let directory = URL(fileURLWithPath: root, isDirectory: true)
        let path = URL(fileURLWithPath: file, relativeTo: directory).standardizedFileURL.path
        return Self(id: id, number: number, path: path, quote: quote)
    }
}

func sourceAnnotationRevision(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).map { String(format: "%02X", $0) }.joined()
}

@MainActor final class SourceAnnotationAnchors {
    private struct Anchor {
        let quote: AISourceQuote
        let offset: Int?
    }

    private var anchors: [String: Anchor] = [:]
    private var revision: String?

    func offset(for target: SourceAnnotationTarget, in text: NSString) -> Int? {
        if let cached = anchors[target.id], cached.quote == target.quote {
            if let offset = cached.offset { return offset }
            guard currentRevision(in: text) == cached.quote.revision else { return nil }
        }
        let quote = target.quote
        let offset: Int?
        if currentRevision(in: text) == quote.revision {
            offset = min(quote.offset, text.length)
        } else if !quote.text.isEmpty {
            let first = text.range(of: quote.text, options: .literal)
            if first.location == NSNotFound {
                offset = nil
            } else {
                let remainder = NSRange(location: first.location + 1, length: text.length - first.location - 1)
                offset = text.range(of: quote.text, options: .literal, range: remainder).location == NSNotFound ? first.location : nil
            }
        } else {
            offset = nil
        }
        if anchors.count >= 500 { anchors.removeAll(keepingCapacity: true) }
        anchors[target.id] = Anchor(quote: quote, offset: offset)
        return offset
    }

    func edit(range: NSRange, delta: Int) {
        revision = nil
        let previousEnd = NSMaxRange(range) - delta
        for (id, anchor) in anchors {
            guard let offset = anchor.offset, offset >= range.location else { continue }
            let next: Int?
            if offset >= previousEnd {
                next = offset + delta
            } else if offset == range.location {
                next = NSMaxRange(range)
            } else {
                next = nil
            }
            if next != offset { anchors[id] = Anchor(quote: anchor.quote, offset: next) }
        }
    }

    func reload() {
        anchors.removeAll(keepingCapacity: true)
        revision = nil
    }

    private func currentRevision(in text: NSString) -> String {
        if let revision { return revision }
        let value = sourceAnnotationRevision(text as String)
        revision = value
        return value
    }
}

@MainActor final class SourceAnnotationOverlay: NSView {
    struct Pin: Equatable {
        let target: SourceAnnotationTarget
        let frame: NSRect
    }

    var onEdit: ((String, NSView) -> Void)?
    private var pins: [Pin] = []
    private var buttons: [String: ActionButton] = [:]

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !buttons.isEmpty, let hit = super.hitTest(point), hit !== self else { return nil }
        return hit
    }

    func display(_ placements: [Pin], palette: Palette) {
        if pins != placements {
            let kept = Set(placements.map(\.target.id))
            for id in buttons.keys where !kept.contains(id) {
                buttons.removeValue(forKey: id)?.removeFromSuperview()
            }
            for pin in placements {
                let button = buttons[pin.target.id] ?? makeButton(pin.target.id)
                if button.frame != pin.frame { button.frame = pin.frame }
            }
            pins = placements
        }
        for pin in pins {
            buttons[pin.target.id]?.setAnnotationNumber(pin.target.number, palette: palette)
        }
    }

    private func makeButton(_ id: String) -> ActionButton {
        let button = ActionButton("") {}
        button.setAccessibilityIdentifier("TeXeed.SourceAnnotation." + id)
        button.wantsLayer = true
        button.layer?.cornerRadius = 10
        button.fire = { [weak self, weak button] in
            if let button { self?.onEdit?(id, button) }
        }
        buttons[id] = button
        addSubview(button)
        return button
    }
}
