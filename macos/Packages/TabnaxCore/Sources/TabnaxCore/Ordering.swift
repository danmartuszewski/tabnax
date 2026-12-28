import Foundation

/// Presentation only. Addresses are allocated before ordering and never reassigned here.
public enum TraversalOrder: String, Codable, CaseIterable, Sendable {
    case stable, recent, alphabetical, state
    public var title: String {
        switch self {
        case .stable: "Stable"
        case .recent: "Most recently used"
        case .alphabetical: "Alphabetical"
        case .state: "Window state"
        }
    }
    public var explanation: String {
        switch self {
        case .stable: "Keeps windows in a steady order, with each app's windows together."
        case .recent: "Current window first, then the ones you used before it, like Command–Tab. Anything not used yet comes last."
        case .alphabetical: "Sort by app name, then window or tab title, using natural text order."
        case .state: "Open windows first, then other Spaces, minimized windows and hidden apps."
        }
    }
    internal func sorted(_ targets: [Target], history: FocusHistory) -> [Target] {
        guard self != .stable else { return targets }
        if self == .recent {
            // Only the bounded focus history can move. Keep all other windows and
            // tabs in catalogue order without sorting the entire desktop.
            let ids = [history.current].compactMap { $0 } + history.recent
            guard !ids.isEmpty else { return targets }
            let ranks = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
            var recent = [Target?](repeating: nil, count: ids.count)
            var rest: [Target] = []
            rest.reserveCapacity(targets.count)
            for target in targets {
                if let rank = ranks[target.id] { recent[rank] = target }
                else { rest.append(target) }
            }
            return recent.compactMap { $0 } + rest
        }
        func stateRank(_ t: Target) -> Int {
            if !t.isRunning { return 5 }
            if !t.available { return 4 }
            if t.hidden { return 3 }
            if t.minimized { return 2 }
            if t.elsewhere { return 1 }
            return 0
        }
        return targets.enumerated().sorted { a, b in
            switch self {
            case .stable, .recent: break
            case .alphabetical:
                let app = a.element.app.localizedStandardCompare(b.element.app)
                if app != .orderedSame { return app == .orderedAscending }
                let title = a.element.title.localizedStandardCompare(b.element.title)
                if title != .orderedSame { return title == .orderedAscending }
            case .state:
                let ar = stateRank(a.element), br = stateRank(b.element)
                if ar != br { return ar < br }
            }
            return a.offset < b.offset
        }.map(\.element)
    }
}
