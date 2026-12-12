import AppKit

struct AIAnnotationDestination {
    let id: String
    let title: String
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
