import AppKit

enum AIReadingPointer: Equatable {
    case arrow, text, link, pen, grab, grabbing, move

    @MainActor var cursor: NSCursor {
        switch self {
        case .arrow: .arrow
        case .text: .iBeam
        case .link: .pointingHand
        case .pen: AIReadingCursorArt.pen
        case .grab: AIReadingCursorArt.grab
        case .grabbing: AIReadingCursorArt.grabbing
        case .move: AIReadingCursorArt.move
        }
    }
}

@MainActor private enum AIReadingCursorArt {
    static let pen = make("pen", hotSpot: .zero, stroke: 1.2, fallback: .crosshair)
    static let grab = make("grab", hotSpot: NSPoint(x: 16, y: 18), stroke: 1.4, fallback: .openHand)
    static let grabbing = make("grabbing", hotSpot: NSPoint(x: 16, y: 18), stroke: 1.4, fallback: .closedHand)
    static let move = make("move", hotSpot: NSPoint(x: 16, y: 16), stroke: 1.4, fallback: .openHand)

    /// The same paths are browser cursor assets. AppKit resolves the drawing
    /// representation at the active screen scale rather than loading a bitmap.
    private static func make(_ name: String, hotSpot: NSPoint, stroke: CGFloat, fallback: NSCursor) -> NSCursor {
        guard let url = Bundle.main.url(forResource: name, withExtension: "svg", subdirectory: "Assets/Cursors"),
              let svg = try? String(contentsOf: url, encoding: .utf8),
              let start = svg.range(of: " d=\""),
              let end = svg[start.upperBound...].firstIndex(of: "\""),
              let path = outline(String(svg[start.upperBound..<end])) else { return fallback }
        let image = NSImage(size: NSSize(width: 32, height: 32), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setFillColor(NSColor.white.cgColor)
            context.setStrokeColor(NSColor.black.cgColor)
            context.setLineWidth(stroke)
            context.setLineJoin(.round)
            context.addPath(path)
            context.drawPath(using: .fillStroke)
            return true
        }
        return NSCursor(image: image, hotSpot: hotSpot)
    }

    private static func outline(_ data: String) -> CGPath? {
        let input = Scanner(string: data)
        input.charactersToBeSkipped = .whitespacesAndNewlines.union(CharacterSet(charactersIn: ","))
        input.locale = Locale(identifier: "en_US_POSIX")
        let path = CGMutablePath()
        func point() -> CGPoint? {
            guard let x = input.scanDouble(), let y = input.scanDouble() else { return nil }
            return CGPoint(x: x, y: y)
        }
        while !input.isAtEnd {
            switch input.scanCharacters(from: .uppercaseLetters) {
            case "M":
                guard let p = point() else { return nil }
                path.move(to: p)
            case "L":
                guard let p = point() else { return nil }
                path.addLine(to: p)
            case "C":
                guard let first = point(), let second = point(), let end = point() else { return nil }
                path.addCurve(to: end, control1: first, control2: second)
            case "Z": path.closeSubpath()
            default: return nil
            }
        }
        return path.isEmpty ? nil : path.copy()
    }
}

/// WPF's thumb cursor state is independent of the amount scrolled by a drag.
struct AIReadingThumbPointer {
    private let origin: NSPoint
    let holdDeadline: Date
    private(set) var phase: AIReadingPointer = .arrow

    init(origin: NSPoint, now: Date = Date()) {
        self.origin = origin
        holdDeadline = now.addingTimeInterval(0.4)
    }

    mutating func update(position: NSPoint, now: Date = Date()) {
        if max(abs(position.x - origin.x), abs(position.y - origin.y)) >= 2 { phase = .grabbing }
        else if phase == .arrow, now >= holdDeadline { phase = .grab }
    }

    func pointer(marking: Bool) -> AIReadingPointer { marking ? .pen : phase }
}
