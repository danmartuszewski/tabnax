import Foundation
import Testing
@testable import TabnaxCore

private func window(_ app: String, _ address: String, process: UUID = UUID(), fold: String = "", available: Bool = true) -> Target {
    Target(id: TargetID(process: process, window: UUID()), app: app, title: app, address: address, available: available, foldAddress: fold)
}

@Test func historyKeepsARecencyStackSoClosingThePreviousWindowFallsBackToTheOneBefore() {
    let a = window("A","j"), b = window("B","k"), c = window("C","l")
    var history = FocusHistory()
    for id in [a.id, b.id, c.id] { history.observe(id) }
    #expect(history.current == c.id); #expect(history.previous == b.id); #expect(history.recent == [b.id, a.id])
    history.observe(a.id) // Revisiting moves a window to the front without duplicating it.
    #expect(history.current == a.id); #expect(history.recent == [c.id, b.id])
    history.retain(live: [a.id, b.id]) // C closed: B is the window before that.
    #expect(history.previous == b.id)
    history.retain(live: [b.id]) // The current window closed; nothing is promoted into its place.
    #expect(history.current == nil); #expect(history.previous == b.id)
    history.observe(b.id); #expect(history.current == b.id); #expect(history.previous == nil)
}

@Test func historyIsBounded() {
    var history = FocusHistory()
    for _ in 0..<(FocusHistory.depth + 10) { history.observe(TargetID(process: UUID(), window: UUID())) }
    #expect(history.recent.count == FocusHistory.depth)
}

@Test func openingStartsOnThePreviouslyUsedWindowWithoutReorderingRows() {
    let a = window("A","j"), b = window("B","k"), c = window("C","l")
    var history = FocusHistory(); history.observe(b.id); history.observe(c.id) // now on C, came from B
    var state = SelectionState(); state.update(.init(windows: [a,b,c], history: history))
    #expect(state.open() == true)
    #expect(state.targets.map(\.id) == [a.id,b.id,c.id])
    #expect(state.highlightedAction == .target(b.id))
    #expect(state.handle(.enter) == .selected(b.id))
}

@Test func openingSkipsAnUnavailablePreviousWindowAndFallsBackToTheTop() {
    let a = window("A","j"), b = window("B","k", available: false), c = window("C","l"), d = window("D","h")
    var history = FocusHistory(); history.observe(d.id); history.observe(b.id); history.observe(c.id)
    var state = SelectionState(); state.update(.init(windows: [a,b,c,d], history: history))
    #expect(state.open() == true); #expect(state.highlightedAction == .target(d.id))
    var empty = SelectionState(); empty.update(.init(windows: [a,c]))
    #expect(empty.open() == false); #expect(empty.cursor == 0)
}

@Test func foldOpensOnThePreviousWindowsAppAndCommitsToThatWindow() {
    let safari = UUID(), mail = UUID()
    let s1 = window("Safari","j",process:safari,fold:"sj"), s2 = window("Safari","k",process:safari,fold:"sk"), m = window("Mail","l",process:mail,fold:"mj")
    let apps = [Target(id:TargetID(process:mail),app:"Mail",title:"Mail",address:"m",foldAddress:"m"),
                Target(id:TargetID(process:safari),app:"Safari",title:"Safari",address:"s",foldAddress:"s")]
    var history = FocusHistory(); history.observe(s2.id); history.observe(m.id)
    var state = SelectionState(); state.configure(mode:.fold); state.update(.init(windows:[s1,s2,m],apps:apps,history:history))
    #expect(state.open() == true); #expect(state.highlightedAction == .branch("s"))
    // The group stands for its most recently used window, not merely its first listed one.
    #expect(state.commitHighlight() == .selected(s2.id))
}

@Test func arrowKeysFollowEachLayout() {
    let one = UUID(), two = UUID()
    let a1 = window("One","j",process:one,fold:"oj"), a2 = window("One","k",process:one,fold:"ok"), a3 = window("One","l",process:one,fold:"ol")
    let b1 = window("Two","u",process:two,fold:"tj")
    let apps = [Target(id:TargetID(process:one),app:"One",title:"One",address:"o",foldAddress:"o"),
                Target(id:TargetID(process:two),app:"Two",title:"Two",address:"t",foldAddress:"t")]
    let snapshot = CatalogueSnapshot(windows:[a1,a2,a3,b1],apps:apps)

    var shore = SelectionState(); shore.update(snapshot); shore.open()
    #expect(shore.handle(.lateral(1)) == .none); #expect(shore.active)

    var canopy = SelectionState(); canopy.configure(mode:.canopy); canopy.update(snapshot); canopy.open()
    _ = canopy.handle(.next); _ = canopy.handle(.next); #expect(canopy.highlightedAction == .target(a3.id))
    #expect(canopy.handle(.lateral(1)) == .changed); #expect(canopy.highlightedAction == .target(b1.id)) // Clamped to the shorter column.
    #expect(canopy.handle(.lateral(1)) == .none)
    #expect(canopy.handle(.lateral(-1)) == .changed); #expect(canopy.highlightedAction == .target(a1.id))

    var fold = SelectionState(); fold.configure(mode:.fold); fold.update(snapshot); fold.open()
    #expect(fold.highlightedAction == .branch("o"))
    #expect(fold.handle(.lateral(1)) == .changed); #expect(fold.prefix == "o")
    _ = fold.handle(.next)
    #expect(fold.handle(.lateral(-1)) == .changed); #expect(fold.prefix.isEmpty); #expect(fold.highlightedAction == .branch("o"))
    #expect(fold.handle(.lateral(-1)) == .none); #expect(fold.active)

    var beacons = SelectionState(); beacons.configure(mode:.beacons); beacons.update(snapshot); beacons.open()
    let first = beacons.highlightedAction
    #expect(beacons.handle(.lateral(1)) == .changed); #expect(beacons.highlightedAction != first)
    #expect(beacons.handle(.lateral(-1)) == .changed); #expect(beacons.highlightedAction == first)
}

@Test func elsewhereWindowsStaySelectable() {
    var far = window("Far","j"); far.elsewhere = true
    var state = SelectionState(); state.update(.init(windows:[far])); state.open()
    #expect(state.navigationItems.map(\.action) == [.target(far.id)])
    #expect(state.handle(.letter("j")) == .selected(far.id))
}

/// Three apps with interleaved windows, opened on C after B after A.
private func interleaved() -> (CatalogueSnapshot, [Target]) {
    let one = UUID(), two = UUID()
    let a1 = window("One","j",process:one,fold:"oj"), b1 = window("Two","k",process:two,fold:"tk"), a2 = window("One","l",process:one,fold:"ol"), b2 = window("Two","pj",process:two,fold:"tj")
    let apps = [Target(id:TargetID(process:one),app:"One",title:"One",address:"o",foldAddress:"o"),
                Target(id:TargetID(process:two),app:"Two",title:"Two",address:"t",foldAddress:"t")]
    var history = FocusHistory(); for t in [b2, a2, b1, a1] { history.observe(t.id) }
    return (.init(windows:[a1,a2,b1,b2],apps:apps,history:history), [a1,b1,a2,b2])
}

@Test func recentShoreIsOneMostRecentlyUsedListLikeTheSystemSwitcher() {
    let (snapshot, byUse) = interleaved()
    var state = SelectionState(); state.configure(ordering:.recent); state.update(snapshot); state.open()
    #expect(state.displayTargets.map(\.id) == byUse.map(\.id))
    // Each further press goes one window further back in time.
    for target in byUse.dropFirst() {
        #expect(state.highlightedAction == .target(target.id)); _ = state.handle(.next)
    }
    #expect(state.highlightedAction == .target(byUse[0].id))
}

@Test func freshOpeningReplacesOldSearchAndUsesTheLatestSnapshotInEveryLayout() {
    let (snapshot, _) = interleaved()
    for mode in DisplayMode.allCases {
        for order in TraversalOrder.allCases {
            var state = SelectionState(); state.configure(mode: mode)
            state.open(snapshot: snapshot, ordering: .recent, memory: SearchMemory())
            _ = state.handle(.beginSearch); _ = state.handle(.query("Two"))
            let version = state.queryRevision, session = state.session
            var latest = snapshot
            latest.history.observe(snapshot.windows[1].id)
            latest.windows[0].title = "Renamed"
            var expected = SelectionState(); expected.configure(mode: mode)
            expected.configure(ordering: order); expected.update(latest)
            let previous = expected.open()
            #expect(state.open(snapshot: latest, ordering: order, memory: nil) == previous)
            #expect(state.session == session + 1 && state.queryRevision == version)
            #expect(state.query == nil && state.prefix.isEmpty && state.searchMemory == nil)
            #expect(state.openingHistory == latest.history)
            #expect(state.targets == expected.targets && state.displayMatches == expected.displayTargets)
            #expect(state.navigationItems == expected.navigationItems)
            #expect(state.highlightedAction == expected.highlightedAction)
            let original = state
            _ = state.handle(.next)
            #expect(state.sharesPresentationLists(with: original))
            _ = state.handle(.beginSearch)
            #expect(!state.sharesPresentationLists(with: original))
        }
    }
}

@Test func firstRecentOpeningSkipsTheCurrentWindowWithoutInventingHistory() {
    let a = window("A","j",fold:"a"), b = window("B","k",fold:"b")
    let apps = [a,b].map { Target(id: .init(process: $0.id.process), app: $0.app, title: $0.app, foldAddress: $0.foldAddress) }
    var history = FocusHistory(); history.observe(a.id)
    for mode in DisplayMode.allCases {
        var state = SelectionState(); state.configure(mode: mode)
        let snapshot = CatalogueSnapshot(windows: [a,b], apps: apps, history: history)
        let previous = state.open(snapshot: snapshot, ordering: .recent, memory: nil)
        #expect(!previous)
        #expect(state.openingHistory.previous == nil)
        _ = state.handle(.beginSearch); _ = state.handle(.escape)
        #expect(state.commitHighlight() == .selected(b.id))
        state.open(snapshot: .init(windows: [a], apps: [apps[0]], history: history), ordering: .recent, memory: nil)
        #expect(state.commitHighlight() == .selected(a.id))
    }
}

@Test func shortcutWarningOnlyCountsAvailableRows() {
    let a = window("A","j",fold:"a")
    let app = Target(id: .init(process: a.id.process), app: "A", title: "A", foldAddress: "a")
    var missing = window("B","")
    var state = SelectionState()
    state.open(snapshot: .init(windows: [a], apps: [app]), ordering: .recent, memory: nil)
    #expect(!state.hasUnassignedShortcuts)
    state.update(.init(windows: [a,missing], apps: [app]))
    #expect(state.hasUnassignedShortcuts)
    missing.available = false
    state.update(.init(windows: [a,missing], apps: [app]))
    #expect(!state.hasUnassignedShortcuts)
}

@Test func appsWithListedWindowsHaveNoRowOfTheirOwnButKeepTheirLetter() {
    var (snapshot, _) = interleaved()
    let idle = Target(id:TargetID(process:UUID()),app:"Idle",title:"Idle",address:"i")
    snapshot.apps.append(idle)
    for mode in [DisplayMode.shore, .beacons, .reel, .keyMap] {
        var state = SelectionState(); state.configure(mode:mode); state.update(snapshot); state.open()
        #expect(state.displayTargets.filter { $0.id.window == nil }.map(\.id) == [idle.id])
        _ = state.handle(.beginSearch); _ = state.handle(.query("one"))
        #expect(state.displayMatches.count == 2 && state.displayMatches.allSatisfy { $0.id.window != nil })
        state.open(); #expect(state.handle(.letter("o")) == .selected(snapshot.apps[0].id))
    }
}

@Test func leavingSearchOrAPrefixReturnsToTheOpeningHighlight() {
    let (snapshot, _) = interleaved()
    for mode in DisplayMode.allCases {
        var state = SelectionState(); state.configure(mode:mode); state.update(snapshot); state.open()
        let opening = state.highlightedAction
        _ = state.handle(.beginSearch)
        #expect(state.highlightedAction == .target(snapshot.history.previous!), "\(mode)")
        _ = state.handle(.query("one")); _ = state.handle(.query(""))
        #expect(state.highlightedAction == .target(snapshot.history.previous!), "\(mode)")
        _ = state.handle(.escape)
        #expect(state.active && state.highlightedAction == opening, "\(mode)")
    }
    var shore = SelectionState(); shore.update(snapshot); shore.open(); let opening = shore.highlightedAction
    for key in [SelectionKey.escape, .backspace] {
        #expect(shore.handle(.letter("p")) == .changed); #expect(shore.highlightedAction != opening)
        _ = shore.handle(key); #expect(shore.prefix.isEmpty && shore.highlightedAction == opening)
    }
    // Fold goes back to the app it was showing, whichever way it is left.
    var fold = SelectionState(); fold.configure(mode:.fold); fold.update(snapshot); fold.open()
    for key in [SelectionKey.escape, .backspace, .lateral(-1)] {
        _ = fold.handle(.prefix("o")); _ = fold.handle(key)
        #expect(fold.highlightedAction == .branch("o"))
    }
}

@Test func heldArrowsKeepMovingExceptThroughFoldLevels() {
    let (snapshot, _) = interleaved()
    var beacons = SelectionState(); beacons.configure(mode:.beacons); beacons.update(snapshot); beacons.open()
    #expect(beacons.handle(.lateral(1), repeated:true) == .changed)
    var fold = SelectionState(); fold.configure(mode:.fold); fold.update(snapshot); fold.open()
    #expect(fold.handle(.lateral(1), repeated:true) == .none); #expect(fold.prefix.isEmpty)
}

@Test func windowsGetTheShortLettersThatAppsWithoutARowWouldHaveTaken() {
    let apps = (0..<5).map { Target(id:TargetID(process:UUID()),app:"App \($0)",title:"App \($0)") }
    var windows = apps.map { Target(id:TargetID(process:$0.id.process,window:UUID()),app:$0.app,title:"Doc") }
    var session = LabelSession()
    let first = session.map(.init(windows:windows,apps:apps))
    #expect(first.apps.allSatisfy { $0.address.isEmpty })
    windows += apps.map { Target(id:TargetID(process:$0.id.process,window:UUID()),app:$0.app,title:"Later") }
    let second = session.map(.init(windows:windows,apps:apps))
    #expect(second.windows.allSatisfy { $0.address.count == 1 })
    #expect(second.windows.prefix(5).map(\.address) == first.windows.map(\.address))
    // Once its last window closes, the app itself becomes a destination and gets a letter.
    let closed = session.map(.init(windows:Array(windows.dropFirst().filter { $0.id.process != apps[0].id.process }),apps:apps))
    #expect(!closed.apps[0].address.isEmpty)
}

@Test func losingTheHighlightedWindowNeverSwitchesToItsNeighbour() {
    let (snapshot, byUse) = interleaved()
    for mode in [DisplayMode.shore, .beacons, .canopy, .reel, .keyMap] {
        var state = SelectionState(); state.configure(mode: mode); state.update(snapshot); state.open()
        #expect(state.highlightedAction == .target(byUse[1].id), "\(mode)")
        var closed = snapshot; closed.windows.removeAll { $0.id == byUse[1].id }
        state.update(closed)
        #expect(state.commitHighlight() == .none, "\(mode)"); #expect(state.active)
        // Moving again is a fresh choice, so letting go works from there.
        _ = state.handle(.next)
        guard case .target(let chosen)? = state.highlightedAction else { Issue.record("No highlight in \(mode)"); continue }
        #expect(state.commitHighlight() == .selected(chosen), "\(mode)")
    }
}

@Test func aSwitchIsOnlyExpectedToReachAWindowThatCanBeNamed() {
    let (snapshot, byUse) = interleaved()
    var state = SelectionState(); state.update(snapshot); state.open()
    #expect(state.windowExpected(after: byUse[3].id) == byUse[3].id)
    // Choosing another app brings its most recently used window forward.
    #expect(state.windowExpected(after: snapshot.apps[1].id) == byUse[1].id)
    // Choosing the app already in front keeps whichever window it has.
    #expect(state.windowExpected(after: snapshot.apps[0].id) == nil)
    #expect(state.windowExpected(after: TargetID(process: UUID(), window: UUID())) == nil)
}
