import Foundation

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
    public let keyboardRows: Int
    public let overflowRows: Int
    public static let overflowColumns = 4
    public let span: CGFloat

    init(alphabet: String, targets: [Target]) {
        // Crop to the configured hand, never to the currently occupied keys or search hits.
        let rows = ["qwertyuiop", "asdfghjkl;", "zxcvbnm,./"]
        let offsets: [CGFloat] = [0, 0.25, 0.75]
        var keys: [(letter: String, row: Int, x: CGFloat)] = []
        for (row, letters) in rows.enumerated() {
            for (column, letter) in letters.enumerated() {
                keys.append((String(letter), row, CGFloat(column) + offsets[row]))
            }
        }
        let configured = Set(alphabet.map(String.init))
        let included = keys.filter { configured.contains($0.letter) }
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
            let letter = String(target.address.dropFirst(head.count))
            if target.address.hasPrefix(head), configured.contains(letter), occupied[letter] == nil {
                occupied[letter] = target.id
            } else {
                overflow.append(target)
            }
        }
        var places: [TargetID: Position] = [:], empty: [(String, Position)] = []
        keyboardRows = occupied.isEmpty ? 0 : bottom - top + 1
        if !occupied.isEmpty {
            for key in keys where (top...bottom).contains(key.row) && key.x + 1 > origin && key.x < origin + width {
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
        memoized(\.keyMap) { KeyMapLayout(alphabet: snapshot.alphabet, targets: displayTargets) }
    }
}
