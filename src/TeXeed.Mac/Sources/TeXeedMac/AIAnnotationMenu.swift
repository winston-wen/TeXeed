import AppKit

struct AIAnnotationDestination {
    let id: String
    let title: String
}

// WPF uses the longest caption plus 70 DIP for the two gutters, padding and border.
// KUMA, Microsoft YaHei UI Regular at 12 DIP, U+0020...U+007E. Shared with the prototype.
enum AnnotationMenuMetrics {
    static let ascii: [CGFloat] = [
        3.5508, 3.7500, 5.2266, 7.6582, 7.0371, 10.6758, 10.4414, 3.0762, 4.0078, 4.0078, 5.4609, 8.9004, 2.8887, 5.1914, 2.8887, 5.1270,
        7.0371, 7.0371, 7.0371, 7.0371, 7.0371, 7.0371, 7.0371, 7.0371, 7.0371, 7.0371, 2.8887, 2.8887, 8.9004, 8.9004, 8.9004, 5.7949,
        12.3750, 8.4434, 7.5293, 8.0273, 9.1406, 6.5977, 6.3750, 8.9238, 9.2813, 3.5273, 4.7520, 7.6172, 6.1582, 11.7246, 9.7559, 9.7793,
        7.3418, 9.7793, 7.8340, 6.9258, 6.8789, 8.9590, 8.1152, 12.2109, 7.7402, 7.2422, 7.4414, 4.0078, 4.9922, 4.0078, 8.9004, 5.3789,
        3.5391, 6.6328, 7.6641, 6.0176, 7.6758, 6.8086, 4.1602, 7.6758, 7.3887, 3.1934, 3.2051, 6.5332, 3.1934, 11.2441, 7.3945, 7.6289,
        7.6641, 7.6758, 4.5820, 5.5547, 4.4707, 7.3945, 6.2988, 9.4746, 6.0820, 6.3516, 5.9004, 4.0078, 3.2285, 4.0078, 8.9004
    ]

    static func width(_ title: String) -> CGFloat {
        title.reduce(70) { total, cluster in
            if let code = cluster.asciiValue, (32...126).contains(code) { return total + ascii[Int(code) - 32] }
            if cluster == "“" || cluster == "”" { return total + 4.5233 }
            if cluster.unicodeScalars.first?.properties.isEmojiPresentation == true { return total + 16.4767 }
            return total + 12
        }
    }
}

/// Keep the original selection or PDF document in representedObject. The destination is independent.
@MainActor final class AIAnnotationMenuItem: NSMenuItem {
    var conversationID: String?

    static func append(to menu: NSMenu, fallback: String, targets: [AIAnnotationDestination],
                       enabled: Bool, target: AnyObject, action: Selector, selection: Any? = nil) {
        func add(_ label: String, _ destination: AIAnnotationDestination?, to parent: NSMenu) {
            let item = AIAnnotationMenuItem(title: label, action: action, keyEquivalent: "")
            item.target = target
            item.isEnabled = enabled
            item.conversationID = destination?.id
            item.representedObject = selection
            if targets.count > 1 { item.toolTip = destination?.title }
            parent.addItem(item)
        }
        guard targets.count > 1 else { add(fallback, targets.first, to: menu); return }
        let names = targets.map { item in
            let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return title.isEmpty ? "新对话" : String(title.prefix(5))
        }
        let counts = Dictionary(names.map { ($0, 1) }, uniquingKeysWith: +)
        var seen = [String: Int]()
        var overflow: NSMenu?
        for (index, destination) in targets.enumerated() {
            let name = names[index]
            seen[name, default: 0] += 1
            let suffix = counts[name] == 1 ? "" : "（\(seen[name, default: 0])）"
            if index == 3 {
                let header = NSMenuItem(title: "批注到会话", action: nil, keyEquivalent: "")
                header.isEnabled = enabled
                let child = NSMenu()
                child.autoenablesItems = false
                header.submenu = child
                menu.addItem(header)
                overflow = child
            }
            if let overflow { add(name + suffix, destination, to: overflow) }
            else { add("批注到会话“\(name)”" + suffix, destination, to: menu) }
        }
    }
}
