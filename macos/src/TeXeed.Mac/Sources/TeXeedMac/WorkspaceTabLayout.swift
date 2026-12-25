import Foundation

enum WorkspaceTabGroup: String, CaseIterable, Codable {
    case left, right
}

enum WorkspaceDisplayPolicy {
    static func prefersCurrentGrid(widthMillimeters: Double, heightMillimeters: Double, builtInApple: Bool) -> Bool {
        guard widthMillimeters.isFinite, heightMillimeters.isFinite,
              widthMillimeters > 0, heightMillimeters > 0 else { return false }
        // Apple markets the 16.2-inch built-in display as 16-inch. Allow for EDID millimeter rounding.
        let maximum = (builtInApple ? 16.25 : 16.0) * 25.4 + 0.75
        return hypot(widthMillimeters, heightMillimeters) <= maximum
    }
}

struct WorkspaceTabReorder {
    let from: Int
    let to: Int

    init?(key: String, before slot: Int, tabs: [String]) {
        guard let from = tabs.firstIndex(of: key) else { return nil }
        let to = min(max(slot > from ? slot - 1 : slot, 0), tabs.count - 1)
        guard to != from else { return nil }
        self.from = from
        self.to = to
    }

    func apply<Element>(to tabs: inout [Element]) {
        let moved = tabs.remove(at: from)
        tabs.insert(moved, at: to)
    }
}

struct WorkspaceTabLayout: Codable, Equatable {
    struct Group: Codable, Equatable {
        var tabs: [String] = []
        var active: String?

        mutating func remove(_ key: String) {
            close([key])
        }

        mutating func retain(_ keys: Set<String>, seen: inout Set<String>) {
            let activeIndex = active.flatMap(tabs.firstIndex(of:)) ?? 0
            tabs = tabs.filter { keys.contains($0) && seen.insert($0).inserted }
            if active.map(tabs.contains) != true { active = tabs.isEmpty ? nil : tabs[min(activeIndex, tabs.count - 1)] }
        }

        mutating func close(_ keys: Set<String>) {
            let activeIndex = active.flatMap(tabs.firstIndex(of:)) ?? 0
            tabs.removeAll { keys.contains($0) }
            if active.map(keys.contains) != false { active = tabs.isEmpty ? nil : tabs[min(activeIndex, tabs.count - 1)] }
        }
    }

    var left = Group()
    var right = Group()
    var focused: WorkspaceTabGroup = .left

    subscript(area: WorkspaceTabGroup) -> Group {
        get { area == .left ? left : right }
        set {
            switch area {
            case .left: left = newValue
            case .right: right = newValue
            }
        }
    }

    func group(owning key: String) -> WorkspaceTabGroup? {
        if left.tabs.contains(key) { return .left }
        if right.tabs.contains(key) { return .right }
        return nil
    }

    mutating func close(_ keys: Set<String>) {
        left.close(keys)
        right.close(keys)
        restoreFocus()
    }

    mutating func reconcile(sources: [String], previews: [String], preferredSource: String?, preferredPreview: String?,
                            placingNewTabsIn destination: WorkspaceTabGroup? = nil) {
        let allowed = Set(sources + previews)
        var seen = Set<String>()
        left.retain(allowed, seen: &seen)
        right.retain(allowed, seen: &seen)
        for (ordinary, list, preferred) in [(WorkspaceTabGroup.left, sources, preferredSource), (.right, previews, preferredPreview)] {
            let area = destination ?? ordinary
            for key in list where seen.insert(key).inserted { self[area].tabs.append(key) }
            if self[area].active == nil { self[area].active = preferred.flatMap { self[area].tabs.contains($0) ? $0 : nil } ?? self[area].tabs.first }
        }
        restoreFocus()
    }

    private mutating func restoreFocus() {
        if self[focused].active == nil, let visible = WorkspaceTabGroup.allCases.first(where: { self[$0].active != nil }) {
            focused = visible
        }
    }

    @discardableResult
    mutating func activate(_ key: String) -> WorkspaceTabGroup? {
        guard let area = group(owning: key) else { return nil }
        self[area].active = key
        focused = area
        return area
    }

    mutating func move(_ key: String, to destination: WorkspaceTabGroup, index: Int?) {
        let previous = group(owning: key)
        let oldIndex = previous == destination ? self[destination].tabs.firstIndex(of: key) : nil
        if let previous { self[previous].remove(key) }
        let proposed = index ?? self[destination].tabs.count
        let adjusted = oldIndex.map { $0 < proposed && index != nil ? proposed - 1 : proposed } ?? proposed
        self[destination].tabs.insert(key, at: min(max(adjusted, 0), self[destination].tabs.count))
        self[destination].active = key
        focused = destination
    }
}
