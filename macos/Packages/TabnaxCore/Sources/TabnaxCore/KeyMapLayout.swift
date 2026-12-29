import Foundation

/// An independent set of labels for Key map with app letters turned off. Reuse an
/// address for as long as it fits, but don't hold a place for a missing destination.
struct AutomaticKeyMap: Sendable {
    private struct Keys: Sendable {
        let book: AddressBook
        let codes: Set<String>

        init(alphabet: String, policy: AssignmentPolicy) {
            let pool = policy == .pairs ? alphabet : AddressBook.extended(alphabet)
            book = try! AddressBook(alphabet: pool, policy: policy)
            // Pairs puts the first family on the keyboard by suffix. Otherwise
            // the last letter of the extended alphabet starts longer codes.
            codes = Set(book.vocabulary.prefix(policy == .pairs ? pool.count : pool.count - 1))
        }
    }

    private let preferred: Keys
    private var expanded: Keys?
    private var previous: [TargetID: String] = [:]

    init(alphabet: String, policy: AssignmentPolicy) {
        preferred = Keys(alphabet: alphabet, policy: policy)
    }

    /// Append the opposite hand in comfort order, then any remaining A–Z keys.
    /// Keep the usual overflow letter last so every preferred key stays usable.
    private mutating func bothHands(startingWith alphabet: String) -> Keys {
        if let expanded { return expanded }
        let prefix = AddressBook.extended(alphabet).last!
        var seen = Set(alphabet)
        seen.insert(prefix)
        let order = HandPreset.left.alphabet + HandPreset.right.alphabet + HandPreset.all.alphabet
        let extra = order.filter { seen.insert($0).inserted }
        let keys = Keys(alphabet: alphabet + extra + String(prefix), policy: preferred.book.policy)
        expanded = keys
        return keys
    }

    private func fill(_ keys: Keys, with targets: ArraySlice<Target>, keeping initial: [TargetID: String] = [:]) -> AddressBook {
        var book = keys.book
        for (id, code) in initial { try? book.pin(id, to: code) }
        for i in targets.indices {
            let id = targets[i].id
            guard let code = previous[id], keys.codes.contains(code) == (i < keys.codes.count) else { continue }
            try? book.pin(id, to: code)
        }
        for target in targets where book.assignments[target.id] == nil {
            _ = try? book.address(for: target.id, name: target.app + " " + target.title)
        }
        return book
    }

    mutating func assign(to snapshot: inout CatalogueSnapshot) {
        let children = snapshot.windows + snapshot.tabs
        let listed = Set(children.map(\.groupOwner))
        let standalone = snapshot.apps.filter { !listed.contains($0.groupOwner) }
        let groups = [snapshot.windows, snapshot.tabs, standalone]
        // Keep existing keys within each category. A newly opened window takes
        // priority over a tab or a windowless app, even if they arrived earlier.
        var destinations: [Target] = [], unavailable: [Target] = []
        for group in groups {
            var otherHand: [Target] = [], remaining: [Target] = []
            for target in group {
                let old = previous[target.id] ?? ""
                if !target.available { unavailable.append(target) }
                else if preferred.codes.contains(old) { destinations.append(target) }
                else if expanded?.codes.contains(old) == true { otherHand.append(target) }
                else { remaining.append(target) }
            }
            destinations += otherHand + remaining
        }
        let expand = snapshot.alphabet.count < 26 && destinations.count > snapshot.alphabet.count
        destinations += unavailable
        let book: AddressBook
        if expand {
            // Allocate the preferred keys first even on a cold start. A name match
            // on the other hand must not displace a window from the chosen hand.
            let split = preferred.codes.count
            let first = fill(preferred, with: destinations.prefix(split))
            let wide = bothHands(startingWith: snapshot.alphabet)
            snapshot.alphabet = wide.book.alphabet
            book = fill(wide, with: destinations.dropFirst(split), keeping: first.assignments)
        } else {
            book = fill(preferred, with: destinations[...])
        }
        previous = book.assignments
        // All 26 keys fit exactly when there is only one code under the prefix.
        // Once two destinations need it the prefix must be kept for disambiguation.
        let useLastKey = snapshot.alphabet.count == 26 && book.policy != .pairs && destinations.count == 26
        func labelled(_ target: Target) -> Target {
            var target = target
            let code = previous[target.id] ?? ""
            target.address = useLastKey ? String(code.prefix(1)) : code
            target.foldAddress = ""
            return target
        }
        snapshot.windows = snapshot.windows.map(labelled)
        snapshot.tabs = snapshot.tabs.map(labelled)
        snapshot.apps = snapshot.apps.map(labelled)
        snapshot.allocated = useLastKey ? Set(snapshot.alphabet.map(String.init)) : book.allocated
        snapshot.keyMapAssignments = nil
        snapshot.automaticKeyMap = true
    }
}

/// Project the shared label book onto the visible keyboard. Never rewrite the book:
/// opening another layout, or a second window, must restore the original shortcuts.
struct KeyMapAssignments: Sendable, Equatable {
    let owners: Set<TargetID>
    let vocabulary: [String]
    let pinnedLabels: [TargetID: String]
    var frozenAddresses: [TargetID: String]?

    func targets(in snapshot: CatalogueSnapshot) -> [Target] {
        let windows = Dictionary(grouping: snapshot.windows, by: \.groupOwner)
        if let frozenAddresses {
            return (snapshot.windows + snapshot.tabs + snapshot.apps).compactMap { target in
                guard let code = frozenAddresses[target.id] else { return nil }
                var target = target
                target.address = code
                if owners.contains(target.id) { target.keyMapWindowCount = windows[target.id.process]?.count ?? 0 }
                return target
            }
        }
        var children = snapshot.windows + snapshot.tabs
        // An app-prefixed pin (e.g. JK) can't follow an immediate app key (J).
        // Its underlying flat label is still reserved for this exact window.
        if !pinnedLabels.isEmpty {
            for i in children.indices {
                if let label = pinnedLabels[children[i].id] { children[i].address = label }
            }
        }
        var singletons: [TargetID: String] = [:]
        var apps: [Target] = []
        for var app in snapshot.apps {
            if owners.contains(app.id), !app.address.isEmpty {
                let owned = windows[app.id.process] ?? []
                if app.isRunning, owned.count == 1 {
                    singletons[owned[0].id] = app.address
                    continue
                }
                app.keyMapWindowCount = owned.count
            }
            apps.append(app)
        }
        guard !singletons.isEmpty else { return children + apps }
        var released = Set<String>()
        for i in children.indices {
            guard let letter = singletons[children[i].id] else { continue }
            released.insert(children[i].address)
            children[i].address = letter
        }

        // Reuse only the labels freed above. Stable one-key destinations, pins and
        // labels held for temporarily missing windows keep their meaning.
        var result = children + apps
        let free = vocabulary.filter(released.contains)
        guard let shortest = free.first else { return result }
        let rank = Dictionary(uniqueKeysWithValues: vocabulary.enumerated().map { ($1, $0) })
        let listed = Set(children.map(\.groupOwner))
        let candidates = result.indices.filter { i in
            let target = result[i]
            return (target.address.isEmpty || target.address.count > shortest.count)
                && (target.id.window != nil || !listed.contains(target.groupOwner))
                && pinnedLabels[target.id] == nil && target.isRunning
        }.sorted { (rank[result[$0].address] ?? .max) < (rank[result[$1].address] ?? .max) }
        var next = free.startIndex
        for i in candidates {
            guard next < free.endIndex else { break }
            guard result[i].address.isEmpty || free[next].count < result[i].address.count else { continue }
            result[i].address = free[next]
            next += 1
        }
        return result
    }
}

/// Shared by the renderer and arrow navigation. Horizontal coordinates are fractions of
/// the available width, so different displays agree on neighbors and on the overflow rows.
public struct KeyMapLayout: Sendable {
    public struct Position: Equatable, Sendable {
        public let row: Int
        public let center: CGFloat
        public let width: CGFloat
    }
    public let positions: [TargetID: Position]
    public let emptyKeys: [(letter: String, position: Position)]
    /// With every A–Z key configured, the last key can lead to the rows below.
    public let overflowPrefix: String?
    public let keyboardRows: Int
    public let overflowRows: Int
    public static let overflowColumns = 4
    public let span: CGFloat

    init(alphabet: String, targets: [Target], automatic: Bool = false, alwaysShowBothHands: Bool = false) {
        // The keyboard frame follows the display preference, never the search hits.
        let rows = ["qwertyuiop", "asdfghjkl;", "zxcvbnm,./"]
        let offsets: [CGFloat] = [0, 0.25, 0.75]
        var keys: [(letter: String, row: Int, x: CGFloat)] = []
        for (row, letters) in rows.enumerated() {
            for (column, letter) in letters.enumerated() {
                keys.append((String(letter), row, CGFloat(column) + offsets[row]))
            }
        }
        let configured = Set(alphabet.map(String.init))
        let visible = alwaysShowBothHands ? Set(HandPreset.all.alphabet.map(String.init)) : configured
        let included = keys.filter { visible.contains($0.letter) }
        let columns = included.map(\.x)
        let top = included.first?.row ?? 0, bottom = included.last?.row ?? 2
        let left = columns.min() ?? 0, right = columns.max() ?? 9
        let width = max(5, right - left + 1), origin = (left + right + 1 - width) / 2
        span = width

        // With two-letter-only assignments the first used family occupies the keyboard
        // by suffix. Show the complete code on every tile, including that first family.
        var head = ""
        if !targets.contains(where: { configured.contains($0.address) }) {
            let heads = Set(targets.filter { $0.address.count == 2 }.map { String($0.address.prefix(1)) })
            head = alphabet.map(String.init).first(where: heads.contains) ?? ""
        }
        var occupied: [String: TargetID] = [:], overflow: [Target] = []
        for target in targets {
            // An assigned app outside the preferred hand can sit beside a pair
            // family on the full board without taking over any of its suffixes.
            let letter = target.address.hasPrefix(head) ? String(target.address.dropFirst(head.count)) : target.address
            if visible.contains(letter), occupied[letter] == nil {
                occupied[letter] = target.id
            } else {
                overflow.append(target)
            }
        }
        let last = String(alphabet.suffix(1))
        overflowPrefix = automatic && head.isEmpty && occupied[last] == nil &&
            overflow.contains { $0.address.count > 1 && $0.address.hasPrefix(last) } ? last : nil
        var places: [TargetID: Position] = [:], empty: [(String, Position)] = []
        let showKeyboard = !occupied.isEmpty || (alwaysShowBothHands && !targets.isEmpty)
        keyboardRows = showKeyboard ? bottom - top + 1 : 0
        if showKeyboard {
            let guides = automatic || alwaysShowBothHands ? included : keys
            for key in guides where (top...bottom).contains(key.row) && key.x + 1 > origin && key.x < origin + width {
                let position = Position(row: key.row - top, center: (key.x + 0.5 - origin) / width, width: 1 / width)
                if let id = occupied[key.letter] { places[id] = position }
                else { empty.append((key.letter, position)) }
            }
        }
        emptyKeys = empty

        // Keep ZJ, ZK, … in the user's letter order, independent of recent switches.
        // Fixed letters outside the hand and destinations without a label remain reachable.
        let order = Array(alphabet)
        func rank(_ target: Target) -> (Int, Substring, Int, String) {
            let code = target.address
            return (code.isEmpty ? .max : code.count, code.dropLast(), code.last.flatMap(order.firstIndex) ?? .max, code)
        }
        let count = Self.overflowColumns
        overflowRows = (overflow.count + count - 1) / count
        let ranked = overflow.map { (id: $0.id, rank: rank($0)) }.sorted { $0.rank < $1.rank }
        for (index, target) in ranked.enumerated() {
            places[target.id] = Position(row: keyboardRows + index / count,
                                         center: (CGFloat(index % count) + 0.5) / CGFloat(count), width: 1 / CGFloat(count))
        }
        positions = places
    }

    /// Keep Tab's order separate. Arrows walk occupied keys in reading order or jump to
    /// the closest key on the next nonempty row, wrapping at either edge.
    func neighbor(of cursor: Int, in items: [NavigationItem], direction: Int, vertical: Bool) -> Int? {
        guard direction != 0 else { return nil }
        let stops = items.enumerated().compactMap { index, item -> (index: Int, position: Position)? in
            guard case .target(let id) = item.action, let position = positions[id] else { return nil }
            return (index, position)
        }.sorted { ($0.position.row, $0.position.center) < ($1.position.row, $1.position.center) }
        guard let here = stops.firstIndex(where: { $0.index == cursor }) else { return nil }
        let step = direction > 0 ? 1 : -1
        if vertical {
            let current = stops[here].position, rows = keyboardRows + overflowRows
            for distance in 1..<rows {
                let row = (current.row + step * distance + rows) % rows
                let candidates = stops.filter { $0.position.row == row }
                if let nearest = candidates.min(by: { abs($0.position.center - current.center) < abs($1.position.center - current.center) }) {
                    return nearest.index
                }
            }
        }
        return stops[(here + step + stops.count) % stops.count].index
    }
}

public extension SelectionState {
    var keyMap: KeyMapLayout {
        memoized(\.keyMap) {
            KeyMapLayout(alphabet: snapshot.alphabet, targets: displayTargets, automatic: snapshot.automaticKeyMap,
                         alwaysShowBothHands: snapshot.keyMapAlwaysShowsBothHands)
        }
    }
}
