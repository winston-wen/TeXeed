import Foundation

struct AITurnFoldState: Encodable, Equatable {
    var collapsed = false
    var group: String? = nil
}

struct AITurnFoldEdit: Encodable {
    let turnId: String
    let before: AITurnFoldState
    let after: AITurnFoldState
}

struct AITurnFoldLayout {
    struct Row {
        let index: Int
        let group: ClosedRange<Int>?
        let compacted: Bool

        var number: String {
            guard compacted, let group else { return "[\(index + 1)]" }
            let separator = group.count == 2 ? ", " : " ~ "
            return "[\(group.lowerBound + 1)\(separator)\(group.upperBound + 1)]"
        }
    }

    enum Action { case toggle, group, reveal }

    private(set) var states: [AITurnFoldState]

    init(_ states: [AITurnFoldState]) {
        self.states = states
    }

    var rows: [Row] {
        var result: [Row] = []
        var index = 0
        while index < states.count {
            guard states[index].collapsed else {
                result.append(Row(index: index, group: nil, compacted: false))
                index += 1
                continue
            }
            let start = index
            let group = effectiveGroup(index)
            while index + 1 < states.count, states[index + 1].collapsed, effectiveGroup(index + 1) == group {
                index += 1
            }
            if group != nil, index > start {
                result.append(Row(index: start, group: start...index, compacted: true))
            } else {
                for member in start...index {
                    let range = index > start && (member == start || member == index) ? start...index : nil
                    result.append(Row(index: member, group: range, compacted: false))
                }
            }
            index += 1
        }
        return result
    }

    mutating func change(_ action: Action, at index: Int) -> Int? {
        guard states.indices.contains(index) else { return nil }
        switch action {
        case .group:
            return changeGroup(at: index)
        case .reveal:
            guard states[index].collapsed else { return nil }
            if let group = effectiveGroup(index) {
                for member in members(of: group, at: index) { states[member].group = nil }
            }
            states[index] = AITurnFoldState()
            return index
        case .toggle:
            if states[index].collapsed {
                if effectiveGroup(index) != nil { return changeGroup(at: index) }
                states[index] = AITurnFoldState()
                return index
            }
            let upper = effectiveGroup(index - 1)
            let lower = effectiveGroup(index + 1)
            states[index] = AITurnFoldState(collapsed: true, group: upper ?? lower)
            if let upper, let lower, upper != lower {
                for member in members(of: lower, at: index + 1) { states[member].group = upper }
            }
            return states[index].group.map { members(of: $0, at: index).lowerBound } ?? index
        }
    }

    private mutating func changeGroup(at index: Int) -> Int? {
        guard let row = rows.first(where: { $0.index == index }), let group = row.group else { return nil }
        let key = row.compacted ? nil : UUID().uuidString
        for member in group { states[member].group = key }
        return group.lowerBound
    }

    private func effectiveGroup(_ index: Int) -> String? {
        guard states.indices.contains(index), states[index].collapsed, let group = states[index].group, !group.isEmpty else { return nil }
        return [index - 1, index + 1].contains { hasGroup(group, at: $0) } ? group : nil
    }

    private func hasGroup(_ group: String, at index: Int) -> Bool {
        states.indices.contains(index) && states[index].collapsed && states[index].group == group
    }

    private func members(of group: String, at index: Int) -> ClosedRange<Int> {
        var before = index
        var after = index
        while hasGroup(group, at: before - 1) { before -= 1 }
        while hasGroup(group, at: after + 1) { after += 1 }
        return before...after
    }
}
