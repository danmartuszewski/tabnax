import Foundation
import Testing
@testable import TabnaxCore

private func mapWindows(_ codes: [String]) -> [Target] {
    codes.map { Target(id: .init(process: UUID(), window: UUID()), app: "Editor", title: "Document \($0)", address: $0) }
}

@Test func keyMapOptionsAreOptInAndOnlyApplyToKeyMap() throws {
    var doc = SettingsDocument()
    doc.mode = .keyMap
    doc.selection.appShortcuts.enabled = true
    doc.selection.appShortcuts.launchClosedApps = true
    doc.selection.appShortcuts.assignments = [.init(bundleID: "test.editor", name: "Editor", path: "/Editor.app", letter: "j")]
    var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(doc)) as? [String: Any])
    for fallback in [nil, "invalid"] as [String?] {
        json["keyMapIgnoresAppLetters"] = fallback
        json["keyMapAlwaysShowsBothHands"] = fallback
        let decoded = try JSONDecoder().decode(SettingsDocument.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded == doc)
    }
    doc.keyMapIgnoresAppLetters = true
    doc.keyMapAlwaysShowsBothHands = true
    #expect(try JSONDecoder().decode(SettingsDocument.self, from: JSONEncoder().encode(doc)) == doc)
    var session = LabelSession(selection: doc.selection)
    for mode in DisplayMode.allCases {
        doc.mode = mode
        #expect(doc.activeAppShortcuts == (mode == .keyMap ? AppShortcutPreferences() : doc.selection.appShortcuts))
        #expect(session.mapForDisplay(.init(), settings: doc).keyMapAlwaysShowsBothHands == (mode == .keyMap))
    }
}

@Test func automaticKeyMapReclaimsAllAssignedLettersAndRestoresTheSharedBook() throws {
    var doc = SettingsDocument()
    doc.mode = .keyMap
    doc.selection.choose(.all)
    doc.selection.alphabet = "abcdefghijklmnoprstuvwxyzq"
    doc.selection.appShortcuts.enabled = true
    doc.selection.appShortcuts.launchClosedApps = true
    let shortcuts = "owzxhpcdfta".map { letter in
        AppAssignment(bundleID: "test.\(letter)", name: "App \(letter)", path: "/\(letter).app", letter: String(letter))
    }
    doc.selection.appShortcuts.assignments = shortcuts
    let app = Target(id: .init(process: UUID()), app: "Editor", title: "Editor", bundleID: shortcuts[0].bundleID)
    let closed = shortcuts.dropFirst().map {
        Target(id: $0.targetID, app: $0.name, title: $0.name, bundleID: $0.bundleID, isRunning: false)
    }
    let windows = (0..<26).map { Target(id: .init(process: app.id.process, window: UUID()), app: app.app, title: "Document \($0)") }
    var source = CatalogueSnapshot(windows: windows, apps: [app] + closed)
    var session = LabelSession(selection: doc.selection)
    let normal = session.mapForDisplay(source, settings: doc)
    let shared = session.pool.assignments
    var state = SelectionState(); state.configure(mode: .keyMap); state.update(normal); state.open()
    #expect(state.keyMap.overflowRows > 0)
    #expect(state.handle(.letter("o")) == .selected(app.id))
    doc.keyMapIgnoresAppLetters = true
    let automatic = session.mapForDisplay(source, settings: doc)
    state.update(automatic); state.open()
    #expect(state.keyMap.overflowRows == 0)
    #expect(state.keyMap.overflowPrefix == nil && state.keyMap.emptyKeys.isEmpty)
    #expect(state.displayTargets.count == 26)
    #expect(Set(state.displayTargets.map(\.address)) == Set(doc.selection.alphabet.map(String.init)))
    #expect(state.targets.allSatisfy { $0.isRunning })
    for target in state.displayTargets {
        state.open()
        #expect(state.handle(.letter(target.address)) == .selected(target.id))
    }
    source.windows.reverse()
    let reordered = session.mapForDisplay(source, settings: doc)
    #expect(reordered.windows.reversed().map(\.address) == automatic.windows.map(\.address))
    #expect(session.pool.assignments == shared)
    source.windows.reverse()
    doc.keyMapIgnoresAppLetters = false
    #expect(session.mapForDisplay(source, settings: doc) == normal)
    doc.keyMapIgnoresAppLetters = true; doc.mode = .shore
    #expect(session.mapForDisplay(source, settings: doc) == normal)
}

@Test func automaticKeyMapExpandsAtTheFirstExtraWindowAndShrinksOnReopening() throws {
    for hand in [HandPreset.right, .left, .both] {
        var doc = SettingsDocument(); doc.mode = .keyMap; doc.keyMapIgnoresAppLetters = true
        doc.selection.choose(hand)
        let windows = mapWindows((0...hand.alphabet.count).map(String.init))
        let small = CatalogueSnapshot(windows: Array(windows.dropLast()))
        var session = LabelSession(selection: doc.selection)
        let compact = session.mapForDisplay(small, settings: doc)
        #expect(compact.alphabet == hand.alphabet)
        #expect(Set(compact.windows.map(\.address)) == Set(hand.alphabet.map(String.init)))

        let crowded = CatalogueSnapshot(windows: windows.reversed())
        let wide = session.mapForDisplay(crowded, settings: doc)
        #expect(wide.alphabet.hasPrefix(hand.alphabet))
        #expect(Set(wide.alphabet) == Set(HandPreset.all.alphabet))
        #expect(wide.windows.dropFirst().reversed().map(\.address) == compact.windows.map(\.address))
        let extra = try #require(wide.windows.first)
        #expect(extra.address.count == 1 && !hand.alphabet.contains(extra.address))
        #expect(session.selection == doc.selection)
        var state = SelectionState(); state.configure(mode: .keyMap)
        state.update(compact); state.open()
        state.update(compact.reconcilingLive(wide))
        #expect(state.snapshot.alphabet == hand.alphabet)
        #expect(!state.claimsLetter(extra.address))
        state.cancel(); state.update(wide); state.open()
        #expect(state.keyMap.overflowRows == 0)
        let positions = state.keyMap.positions
        _ = state.handle(.beginSearch); _ = state.handle(.query(extra.title))
        #expect(state.keyMap.positions == positions)
        _ = state.handle(.escape)
        #expect(state.handle(.letter(extra.address)) == .selected(extra.id))

        state.open()
        let shrunk = session.mapForDisplay(small, settings: doc)
        state.update(wide.reconcilingLive(shrunk))
        #expect(state.keyMap.positions == positions)
        #expect(state.handle(.letter(extra.address)) == .none)
        state.cancel(); state.update(shrunk); state.open()
        #expect(state.snapshot.alphabet == hand.alphabet)
        #expect(shrunk.windows == compact.windows)
        #expect(state.keyMap.overflowRows == 0)
    }
}

@Test func fixedKeyMapKeepsPreferredKeysInPlaceWithoutClaimingUnusedLetters() throws {
    for alphabet in [HandPreset.right.alphabet, HandPreset.left.alphabet, HandPreset.both.alphabet, "asdfgh"] {
        for policy in [AssignmentPolicy.stable, .pairs] {
            var doc = SettingsDocument()
            doc.mode = .keyMap
            doc.keyMapIgnoresAppLetters = true
            doc.selection.alphabet = alphabet
            doc.selection.policy = policy
            let windows = mapWindows((0..<(alphabet.count + 4)).map(String.init))
            let small = CatalogueSnapshot(windows: Array(windows.prefix(alphabet.count)))
            var session = LabelSession(selection: doc.selection)
            let compact = session.mapForDisplay(small, settings: doc)
            var state = SelectionState()
            state.configure(mode: .keyMap); state.update(compact); state.open()
            let original = state
            doc.keyMapAlwaysShowsBothHands = true
            let fixed = session.mapForDisplay(small, settings: doc)
            #expect(fixed.alphabet == alphabet)
            #expect(fixed.windows == compact.windows && fixed.allocated == compact.allocated)
            state.update(fixed)
            #expect(!state.rendersSame(as: original))
            let map = state.keyMap
            #expect(map.span == 10 && map.keyboardRows == 3 && map.overflowRows == 0)
            #expect(Set(map.emptyKeys.map(\.letter)) == Set(HandPreset.all.alphabet.map(String.init)).subtracting(alphabet.map(String.init)))
            for key in map.emptyKeys { #expect(!state.claimsLetter(key.letter)) }

            state.cancel()
            let wide = session.mapForDisplay(.init(windows: windows), settings: doc)
            state.update(wide); state.open()
            #expect(state.keyMap.overflowRows == 0)
            for target in fixed.windows {
                #expect(state.keyMap.positions[target.id] == map.positions[target.id])
            }
            let extra = try #require(wide.windows.last)
            let guide = try #require(map.emptyKeys.first { $0.letter == String(extra.address.suffix(1)) })
            #expect(state.keyMap.positions[extra.id] == guide.position)
            for letter in extra.address.dropLast() { #expect(state.handle(.letter(String(letter))) == .changed) }
            #expect(state.handle(.letter(guide.letter)) == .selected(extra.id))
            state.update(session.mapForDisplay(small, settings: doc)); state.open()
            #expect(state.keyMap.positions == map.positions)
            doc.keyMapAlwaysShowsBothHands = false
            #expect(session.mapForDisplay(small, settings: doc) == compact)
        }
    }
}

@Test func automaticKeyMapFillsSelectedKeysFirstEvenOnAColdStart() throws {
    for policy in [AssignmentPolicy.stable, .pairs] {
        var doc = SettingsDocument(); doc.mode = .keyMap; doc.keyMapIgnoresAppLetters = true
        doc.selection.policy = policy
        let alphabet = doc.selection.alphabet
        var session = LabelSession(selection: doc.selection)
        for count in [14, 26, 30, 11, 10] {
            let source = CatalogueSnapshot(windows: mapWindows((0..<count).map(String.init)))
            let mapped = session.mapForDisplay(source, settings: doc)
            let codes = mapped.windows.map(\.address)
            #expect(Set(codes).count == count)
            let first = codes.prefix(alphabet.count).map { String($0.suffix(1)) }
            #expect(Set(first) == Set(alphabet.map(String.init)))
            var state = SelectionState(); state.configure(mode: .keyMap); state.update(mapped); state.open()
            #expect(state.keyMap.overflowRows == (count <= 26 ? 0 : policy == .pairs ? 1 : 2))
            for target in mapped.windows {
                state.open()
                var effect = SelectionEffect.none
                for letter in target.address { effect = state.handle(.letter(String(letter))) }
                #expect(effect == .selected(target.id))
            }
        }
    }
}

@Test func automaticKeyMapOnlyExpandsForSelectableDestinations() {
    var doc = SettingsDocument(); doc.mode = .keyMap; doc.keyMapIgnoresAppLetters = true
    doc.includeMinimized = false; doc.includeHidden = false; doc.browsers.enabled = false
    var session = LabelSession(selection: doc.selection)
    var source = CatalogueSnapshot(windows: mapWindows((0..<13).map(String.init)), tabs: mapWindows(["inbox"]))
    source.windows[10].hidden = true; source.windows[11].minimized = true; source.windows[12].available = false
    source.apps = [Target(id: .init(process: source.windows[0].id.process), app: "Editor", title: "Editor")]
    let compact = session.mapForDisplay(source, settings: doc)
    #expect(compact.alphabet == doc.selection.alphabet)
    doc.browsers.enabled = true
    let wide = session.mapForDisplay(source, settings: doc)
    #expect(wide.alphabet.count == 26 && wide.tabs[0].address.count == 1)
    #expect(wide.windows.prefix(10).map(\.address) == compact.windows.prefix(10).map(\.address))
    doc.keyMapIgnoresAppLetters = false
    #expect(session.mapForDisplay(source, settings: doc).alphabet == doc.selection.alphabet)
    doc.mode = .shore; doc.keyMapIgnoresAppLetters = true
    #expect(session.mapForDisplay(source, settings: doc).alphabet == doc.selection.alphabet)
}

@Test func automaticKeyMapFillsVisibleWindowsBeforeTabsAndKeepsOpenKeysFrozen() throws {
    var doc = SettingsDocument(); doc.mode = .keyMap; doc.keyMapIgnoresAppLetters = true
    doc.includeMinimized = false; doc.includeHidden = false
    doc.exclusions.titles = [.init(pattern: "Private")]
    doc.selection.choose(.all)
    let count = 25 // The 26th letter starts overflow codes when more than 26 items are present.
    var windows = mapWindows((0..<(count+1)).map(String.init))
    windows[0].hidden = true; windows[1].minimized = true; windows[2].title = "Private"
    var source = CatalogueSnapshot(windows: windows,
        apps: [Target(id: .init(process: UUID()), app: "Player", title: "Player")],
        tabs: mapWindows(["a","b","c","d"]))
    var session = LabelSession(selection: doc.selection)
    let start = session.mapForDisplay(source, settings: doc)
    #expect(start.windows.count == count - 2)
    #expect(start.tabs.filter { $0.address.count == 1 }.count == 2)
    #expect(start.suppressedIDs.contains(windows[2].id))
    source.windows += mapWindows(["e","f","g"])
    let crowded = session.mapForDisplay(source, settings: doc)
    #expect(crowded.windows.filter { $0.address.count == 1 }.count == count)
    #expect((crowded.tabs + crowded.apps).allSatisfy { $0.address.count > 1 })
    let overflow = try #require(crowded.windows.first { $0.address.count > 1 })
    let removed = try #require(crowded.windows.first { $0.address.count == 1 })
    source.windows.removeAll { $0.id == removed.id }
    let next = session.mapForDisplay(source, settings: doc)
    #expect(next.windows.first { $0.id == overflow.id }?.address == removed.address)
    var state = SelectionState(); state.configure(mode: .keyMap); state.update(crowded); state.open()
    #expect(state.keyMap.emptyKeys.map(\.letter) == ["z"])
    state.update(crowded.reconcilingLive(next))
    #expect(state.handle(.letter(removed.address)) == .none)
    #expect(state.handle(.letter(String(overflow.address.prefix(1)))) == .changed)
    #expect(state.handle(.letter(String(overflow.address.suffix(1)))) == .selected(overflow.id))
    state.update(next); state.open()
    #expect(state.handle(.letter(removed.address)) == .selected(overflow.id))
}

@Test func automaticKeyMapHonorsPairPolicyAndOverflowPrefix() throws {
    for policy in [AssignmentPolicy.stable, .pairs] {
        var doc = SettingsDocument(); doc.mode = .keyMap; doc.keyMapIgnoresAppLetters = true
        doc.selection.choose(.all); doc.selection.policy = policy
        var session = LabelSession(selection: doc.selection)
        let source = CatalogueSnapshot(windows: mapWindows((0..<30).map(String.init)))
        let mapped = session.mapForDisplay(source, settings: doc)
        var state = SelectionState(); state.configure(mode: .keyMap); state.update(mapped); state.open()
        #expect(state.keyMap.overflowRows == (policy == .pairs ? 1 : 2))
        #expect(state.keyMap.overflowPrefix == (policy == .pairs ? nil : "z"))
        #expect(mapped.windows.filter { $0.address.count == 1 }.count == (policy == .pairs ? 0 : 25))
        for target in mapped.windows where target.address.count == 2 {
            state.open()
            #expect(state.handle(.letter(String(target.address.prefix(1)))) == .changed)
            #expect(state.handle(.letter(String(target.address.suffix(1)))) == .selected(target.id))
        }
    }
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
    let fixed = KeyMapLayout(alphabet: AddressBook.rightHand, targets: windows, alwaysShowBothHands: true)
    #expect(fixed.positions[windows[1].id]?.row == 1) // JJ
    #expect(fixed.positions[windows[2].id]?.row == 0) // JU
    #expect(fixed.positions[windows[3].id]?.row == 1) // Assigned A outside the hand
    #expect(fixed.positions[windows[0].id]?.row == 3) // KJ still belongs in overflow
    #expect(fixed.positions[windows[4].id]?.row == 3)
    let missing = KeyMapLayout(alphabet: AddressBook.rightHand, targets: [windows[4]])
    #expect(missing.keyboardRows == 0 && missing.overflowRows == 1)
    #expect(missing.positions[windows[4].id]?.row == 0)
}
