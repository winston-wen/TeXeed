import Foundation

/// A trackpad gesture belongs to its original triplet until all contacts lift.
struct WorkspaceThreeFingerSwipe {
    struct Contact {
        let id: AnyHashable
        /// Both axes are expressed in fractions of the trackpad's width.
        let position: CGPoint
    }

    private enum Phase { case idle, tracking, releasing, rejected }
    private var phase = Phase.idle
    private var origins: [AnyHashable: CGPoint] = [:]
    private var direction: Int?

    var ownsScroll: Bool { phase == .tracking || phase == .releasing }

    mutating func update(_ contacts: [Contact], cancelled: Bool = false) -> Int? {
        guard !cancelled else { self = .init(); return nil }
        if contacts.isEmpty {
            let step = ownsScroll ? direction : nil
            self = .init()
            return step
        }
        guard contacts.count <= 3 else { phase = .rejected; direction = nil; return nil }

        switch phase {
        case .idle:
            guard contacts.count == 3 else { return nil }
            origins = Dictionary(contacts.map { ($0.id, $0.position) }, uniquingKeysWith: { first, _ in first })
            guard origins.count == 3 else { phase = .rejected; return nil }
            phase = .tracking
        case .tracking, .releasing:
            guard contacts.allSatisfy({ origins[$0.id] != nil }) else {
                phase = .rejected; direction = nil; return nil
            }
            if contacts.count < 3 { phase = .releasing; return nil }
            guard phase == .tracking else { phase = .rejected; direction = nil; return nil }
            var x: CGFloat = 0, y: CGFloat = 0
            var minX = CGFloat.infinity, maxX = -CGFloat.infinity
            for contact in contacts {
                guard let origin = origins[contact.id] else { continue }
                let dx = contact.position.x - origin.x
                x += dx
                y += contact.position.y - origin.y
                minX = min(minX, dx); maxX = max(maxX, dx)
            }
            direction = nil
            // Require translation, not a pinch, a resting third finger, or a vertical swipe.
            if abs(x) >= 3 * 0.13, abs(x) > abs(y) * 1.5,
               (x < 0 ? maxX <= -0.045 : minX >= 0.045) {
                direction = x < 0 ? 1 : -1
            }
        case .rejected: break
        }
        return nil
    }
}
