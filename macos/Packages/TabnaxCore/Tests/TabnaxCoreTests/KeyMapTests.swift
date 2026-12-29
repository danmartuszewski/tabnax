import Foundation
import Testing
@testable import TabnaxCore

private func mapWindows(_ codes: [String]) -> [Target] {
    codes.map { Target(id: .init(process: UUID(), window: UUID()), app: "Editor", title: "Document \($0)", address: $0) }
}

@Test func keyMapUsesPhysicalPositionsInEveryPresetRegardlessOfAllocationOrder() throws {
    #expect(DisplayMode(saved: "keymap") == .keyMap)
    #expect(Placement.defaults(for: .keyMap).anchor == .center)
    for alphabet in HandPreset.allCases.map(\.alphabet) + ["zqypmh"] {
        let windows = mapWindows(alphabet.map(String.init))
        let map = KeyMapLayout(alphabet: alphabet, targets: windows)
        #expect(map.positions.count == windows.count)
        #expect(map.keyboardRows == (alphabet == HandPreset.both.alphabet ? 2 : 3))
        #expect(map.overflowRows == 0)
        for window in windows {
            let position = try #require(map.positions[window.id])
            #expect(position.row == ["qwertyuiop", "asdfghjkl", "zxcvbnm"].firstIndex { $0.contains(window.address) })
            #expect(position.center >= position.width/2 - 0.0001)
            #expect(position.center <= 1 - position.width/2 + 0.0001)
            let alone = KeyMapLayout(alphabet: String(alphabet.reversed()), targets: [window])
            #expect(alone.positions[window.id] == position)
        }
    }
    let homeRow = KeyMapLayout(alphabet: "asdfgh", targets: mapWindows(["d", "f"]))
    #expect(homeRow.keyboardRows == 1)
    #expect(homeRow.positions.values.allSatisfy { $0.row == 0 })
}

@Test func keyMapOpensOnPreviousWindowAndMovesGeometricallyWithoutReorderingTab() {
    let windows = mapWindows(["j", "m", "u", "k", "i", "h", "n"])
    var history = FocusHistory()
    history.observe(windows[0].id); history.observe(windows[2].id)
    var state = SelectionState(); state.configure(mode: .keyMap)
    state.update(.init(windows: windows, history: history)); state.open()
    #expect(state.highlightedTarget?.address == "j")
    let places = state.keyMap.positions
    _ = state.handle(.lateral(1))
    #expect(state.highlightedTarget?.address == "k")
    _ = state.handle(.vertical(-1))
    #expect(state.highlightedTarget?.address == "i")
    _ = state.handle(.lateral(-1))
    #expect(state.highlightedTarget?.address == "u")
    _ = state.handle(.vertical(1))
    #expect(state.highlightedTarget?.address == "j")
    _ = state.handle(.next)
    #expect(state.highlightedTarget?.address == "m")
    _ = state.handle(.vertical(1))
    #expect(state.highlightedTarget?.address == "i")
    _ = state.handle(.beginSearch); _ = state.handle(.query("Document k"))
    #expect(state.keyMap.positions == places)
    #expect(state.select(windows[0].id) == .none)
    #expect(state.handle(.enter) == .selected(windows[3].id))
    state.configure(ordering: .recent); state.open()
    #expect(state.keyMap.positions == places)
    #expect(state.commitHighlight() == .selected(windows[0].id))
}

@Test func keyMapSkipsDisabledKeysAndKeepsOverflowReachableDuringPrefixes() {
    var windows = mapWindows(["j", "k", "l", "zu", "zk", "zj", "zzj", ""])
    windows[1].available = false
    var state = SelectionState(); state.configure(mode: .keyMap)
    state.update(.init(windows: windows)); state.open()
    let map = state.keyMap
    #expect(map.overflowRows == 2)
    #expect(map.positions[windows[7].id]?.row == 4)
    #expect(map.positions == KeyMapLayout(alphabet: AddressBook.rightHand, targets: windows.reversed()).positions)
    _ = state.handle(.lateral(1))
    #expect(state.highlightedTarget?.address == "l")
    _ = state.handle(.vertical(1))
    #expect(state.highlightedTarget?.address == "zu")
    _ = state.handle(.vertical(1))
    #expect(state.highlightedTarget?.address == "")
    _ = state.handle(.letter("z"))
    #expect(state.keyMap.positions == map.positions)
    #expect(state.select(windows[0].id) == .none)
    _ = state.handle(.highlight(.target(windows[5].id)))
    _ = state.handle(.lateral(1))
    #expect(state.highlightedTarget?.address == "zk")
    #expect(state.handle(.letter("j")) == .selected(windows[5].id))
}

@Test func keyMapHandlesPairsFixedLettersAndMissingLabelsWithoutLosingTargets() {
    let windows = mapWindows(["kj", "jj", "ju", "a", ""])
    let map = KeyMapLayout(alphabet: AddressBook.rightHand, targets: windows)
    #expect(map.positions.count == windows.count)
    #expect(map.positions[windows[0].id]?.row == 3)
    #expect(map.positions[windows[1].id]?.row == 1)
    #expect(map.positions[windows[2].id]?.row == 0)
    #expect(map.positions[windows[3].id]?.row == 3)
    let missing = KeyMapLayout(alphabet: AddressBook.rightHand, targets: [windows[4]])
    #expect(missing.keyboardRows == 0 && missing.overflowRows == 1)
    #expect(missing.positions[windows[4].id]?.row == 0)
}
