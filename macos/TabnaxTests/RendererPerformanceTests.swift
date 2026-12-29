import XCTest
import AppKit
@testable import Tabnax
import TabnaxCore

/// Behavioral coverage for preparing and reusing native switcher views. Timing belongs in
/// the profiling harness; these tests protect interaction and invalidation while views persist.
final class RendererPerformanceTests: XCTestCase {
    @MainActor private final class DrawProbe: NSView {
        var draws = 0
        override func draw(_ dirtyRect: NSRect) { draws += 1 }
    }

    @MainActor func testLargeCataloguesMaterializeViewportAndPreserveOffscreenAccessibilityAndSelection() throws {
        let process = UUID()
        let targets = (0..<1000).map { index in
            Target(id: .init(process: process, window: UUID()), app: "Large app", title: "Window \(index)",
                   address: "j\(index)", foldAddress: "j\(index)")
        }
        let snapshot = CatalogueSnapshot(windows: targets, apps: [Target(id: .init(process: process), app: "Large app", title: "Large app", foldAddress: "j")])
        for mode in DisplayMode.allCases {
            let presenter = SwitcherPresenter(); presenter.previewOnly = true
            presenter.previewSize = CGSize(width: 900, height: 600)
            defer { presenter.dismiss() }
            var state = opened(snapshot, mode: mode)
            _ = state.handle(.beginSearch); _ = state.handle(.query("Window"))
            presenter.present(state, icons: [:], status: "")
            XCTAssertLessThan(targetRows(presenter).count, 128, mode.rawValue)
            let scroll = try XCTUnwrap(descendants(presenter.embeddedView).compactMap { $0 as? NSScrollView }.first)
            let document = try XCTUnwrap(scroll.documentView)
            let elements = (document.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }
            XCTAssertEqual(elements.count, 1000, "Offscreen destinations remain accessible in \(mode)")
            let last = try XCTUnwrap(elements.last)
            last.setAccessibilityFocused(true)
            XCTAssertNotNil(try row("j999", in: presenter))
            XCTAssertLessThan(targetRows(presenter).count, 128)
            _ = state.handle(.highlight(.target(targets.last!.id)))
            presenter.present(state, icons: [:], status: "")
            let selected = try row("j999", in: presenter)
            XCTAssertTrue(scroll.contentView.bounds.intersects(selected.frame), "Keyboard navigation reveals offscreen target in \(mode)")
            var choices: [(TargetID, UInt64)] = []
            presenter.onChoose = { choices.append(($0, $1)) }
            XCTAssertTrue(last.accessibilityPerformPress())
            XCTAssertEqual(choices.map(\.0), [targets.last!.id]); XCTAssertEqual(choices.map(\.1), [state.session])
            presenter.dismiss()
            XCTAssertFalse(last.accessibilityPerformPress(), "Old accessibility entries cannot select in a dismissed session")
        }
    }

    @MainActor func testVirtualizedRowsUpdateSearchAvailabilityAndRejectOldSessions() throws {
        let process = UUID()
        var targets = (0..<300).map { Target(id: .init(process: process, window: UUID()), app: "App", title: "Window \($0)", address: "j\($0)", foldAddress: "j\($0)") }
        func snapshot() -> CatalogueSnapshot { .init(windows: targets, apps: [Target(id: .init(process: process), app: "App", title: "App", foldAddress: "j")]) }
        let presenter = presenter(); presenter.previewOnly = true
        defer { presenter.dismiss() }
        var state = opened(snapshot())
        presenter.present(state, icons: [:], status: "")
        let scroll = try XCTUnwrap(descendants(presenter.embeddedView).compactMap { $0 as? NSScrollView }.first)
        let document = try XCTUnwrap(scroll.documentView)
        let old = try XCTUnwrap((document.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }.last)
        targets[299].available = false; targets[299].title = "Renamed"
        state.update(snapshot()); presenter.present(state, icons: [:], status: "")
        XCTAssertFalse(old.accessibilityPerformPress())
        _ = state.handle(.beginSearch); _ = state.handle(.query("Renamed"))
        presenter.present(state, icons: [:], status: "")
        XCTAssertEqual(targetRows(presenter).count, 1)
        XCTAssertFalse(try row("j299", in: presenter).isEnabled)
        presenter.dismiss(); state.cancel(); state.open(); presenter.present(state, icons: [:], status: "")
        XCTAssertFalse(old.accessibilityPerformPress())
    }

    @MainActor func testOpeningDrawsPendingContentBeforeReturningIncludingAfterDismissal() throws {
        let presenter = presenter()
        let panel = try XCTUnwrap(presenter.embeddedView.window)
        defer { presenter.dismiss() }
        // Attach to the frame view so body reconciliation does not remove the probe.
        let frame = try XCTUnwrap(panel.contentView?.superview)
        let probe = DrawProbe(frame: NSRect(x: 20, y: 20, width: 10, height: 10))
        frame.addSubview(probe)
        var state = opened(fixture())
        probe.needsDisplay = true
        presenter.present(state, icons: [:], status: "")
        XCTAssertTrue(panel.isVisible)
        XCTAssertGreaterThan(probe.draws, 0, "Opening must draw before on-open refresh can be queued.")

        presenter.dismiss()
        state.cancel(); state.open()
        let previousDraws = probe.draws
        probe.needsDisplay = true
        presenter.present(state, icons: [:], status: "")
        XCTAssertGreaterThan(probe.draws, previousDraws, "Reopening must service drawing invalidated while hidden.")
    }

    private func fixture() -> CatalogueSnapshot {
        let alpha = UUID(), beta = UUID()
        let windows = [
            Target(id: .init(process: alpha, window: UUID()), app: "Alpha", title: "Alpha one", address: "j", foldAddress: "ij"),
            Target(id: .init(process: beta, window: UUID()), app: "Beta", title: "Beta one", address: "k", foldAddress: "oj"),
            Target(id: .init(process: alpha, window: UUID()), app: "Alpha", title: "Alpha two", address: "l", foldAddress: "ik")
        ]
        let tab = Target(id: .init(process: UUID(), window: UUID()), app: "Alpha", title: "Alpha tab", address: "uu", foldAddress: "il", owner: alpha)
        let apps = [
            Target(id: .init(process: alpha), app: "Alpha", title: "Alpha", address: "i", foldAddress: "i"),
            Target(id: .init(process: beta), app: "Beta", title: "Beta", address: "o", foldAddress: "o")
        ]
        var history = FocusHistory(); history.observe(windows[1].id); history.observe(windows[0].id)
        return .init(windows: windows, apps: apps, allocated: Set((windows + apps + [tab]).map(\.address)), tabs: [tab], history: history)
    }

    @MainActor private func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants)
    }

    @MainActor private func targetRows(_ presenter: SwitcherPresenter) -> [NSButton] {
        descendants(presenter.embeddedView).compactMap { $0 as? NSButton }
            .filter { $0.accessibilityIdentifier().hasPrefix("target-") }
    }

    @MainActor private func row(_ address: String, in presenter: SwitcherPresenter) throws -> NSButton {
        try XCTUnwrap(targetRows(presenter).first { $0.accessibilityIdentifier() == "target-\(address)" })
    }

    @MainActor private func field(_ text: String, in view: NSView) throws -> NSTextField {
        try XCTUnwrap(descendants(view).compactMap { $0 as? NSTextField }.first { $0.stringValue == text })
    }

    @MainActor private func presenter() -> SwitcherPresenter {
        let presenter = SwitcherPresenter()
        presenter.settings.mode = .canopy
        presenter.settings.appearance.preset = .graphite
        presenter.settings.appearance.source = .light
        return presenter
    }

    @MainActor func testMovingTheHighlightUpdatesSelectionAndCaptionWithoutMovingThePanel() throws {
        for mode in [DisplayMode.shore, .reel, .canopy, .beacons, .keyMap] {
            let presenter = presenter(); presenter.previewOnly = true
            defer { presenter.dismiss() }
            let snapshot = fixture()
            var state = opened(snapshot, mode: mode)
            presenter.present(state, icons: [:], status: "")
            let initial = try XCTUnwrap(presenter.panels.first?.frame)
            let original = try row(mode == .canopy ? "oj" : "k", in: presenter)
            let next = try row(mode == .canopy ? "ij" : "j", in: presenter)
            let selectedColor = original.layer?.backgroundColor
            XCTAssertEqual(original.accessibilityValue() as? String, "Selected")
            for id in [snapshot.windows[0].id, snapshot.windows[1].id, snapshot.windows[0].id] {
                _ = state.handle(.highlight(.target(id)))
                presenter.desktopSpotlightReady.toggle()
                presenter.present(state, icons: [:], status: "")
                let isFirst = id == snapshot.windows[0].id
                XCTAssertEqual(presenter.panels.first?.frame, initial)
                XCTAssertEqual(original.accessibilityValue() as? String, isFirst ? "" : "Selected")
                XCTAssertEqual(next.accessibilityValue() as? String, isFirst ? "Selected" : "")
                XCTAssertEqual((isFirst ? next : original).layer?.backgroundColor, selectedColor)
                XCTAssertNotEqual((isFirst ? original : next).layer?.backgroundColor, selectedColor)
                if mode == .reel || mode == .keyMap {
                    XCTAssertNotNil(try field(isFirst ? "Alpha one — Alpha" : "Beta one — Beta", in: presenter.embeddedView))
                }
            }
            // A full refresh must see the selection stored on the row, too.
            presenter.present(state, icons: [:], status: "Status changed")
            XCTAssertEqual(next.accessibilityValue() as? String, "Selected")
            XCTAssertEqual(original.accessibilityValue() as? String, "")
        }
    }

    @MainActor func testMidSizedListOnlyAttachesNearbyRowsAndScrollsBothDirections() throws {
        let windows = (0..<100).map {
            Target(id: .init(process: UUID(), window: UUID()), app: "App", title: "Doc \($0)", address: "j\($0)")
        }
        let presenter = presenter(); presenter.previewOnly = true
        presenter.previewSize = CGSize(width: 440, height: 540)
        defer { presenter.dismiss() }
        var state = opened(.init(windows: windows), mode: .shore)
        presenter.present(state, icons: [:], status: "")
        let scroll = try XCTUnwrap(descendants(presenter.embeddedView).compactMap { $0 as? NSScrollView }.first)
        let elements = try XCTUnwrap(scroll.documentView?.accessibilityChildren() as? [NSAccessibilityElement])
        XCTAssertEqual(elements.count, windows.count)
        for index in [1, 99, 0, 50] {
            _ = state.handle(.highlight(.target(windows[index].id)))
            presenter.present(state, icons: [:], status: "")
            let selected = try row("j\(index)", in: presenter)
            XCTAssertTrue(scroll.documentVisibleRect.contains(selected.frame))
            XCTAssertLessThan(targetRows(presenter).count, 20)
            XCTAssertEqual(selected.accessibilityValue() as? String, "Selected")
            XCTAssertEqual(elements[index].accessibilityValue() as? String, "Selected")
            XCTAssertEqual(elements.filter { ($0.accessibilityValue() as? String) == "Selected" }.count, 1)
        }
    }

    @MainActor func testTitleRefreshDoesNotResizeThePanelToItsProvisionalHeight() throws {
        let presenter = presenter(); presenter.previewOnly = true
        defer { presenter.dismiss() }
        var snapshot = fixture(), state = opened(snapshot)
        presenter.present(state, icons: [:], status: "")
        let panel = try XCTUnwrap(presenter.panels.first)
        let initial = panel.frame
        let resizes = Locked(0)
        let observer = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification,
            object: panel, queue: nil) { _ in resizes.withValue { $0 += 1 } }
        defer { NotificationCenter.default.removeObserver(observer) }

        snapshot.windows[0].title = "Updated document"
        state.update(snapshot)
        presenter.present(state, icons: [:], status: "")
        XCTAssertNotNil(try field("Updated document", in: row("ij", in: presenter)))
        XCTAssertEqual(panel.frame, initial)
        XCTAssertEqual(resizes.withValue { $0 }, 0)
    }

    @MainActor func testFoldNavigationKeepsTheAppAndItsChildrenInSync() throws {
        var snapshot = fixture()
        let presenter = presenter(); presenter.previewOnly = true
        defer { presenter.dismiss() }
        var state = opened(snapshot, mode: .fold)
        func present(_ key: SelectionKey) {
            _ = state.handle(key)
            presenter.present(state, icons: [:], status: "")
        }
        present(.highlight(.branch("i")))
        let buttons = descendants(presenter.embeddedView).compactMap { $0 as? NSButton }
        let alpha = try XCTUnwrap(buttons.first { $0.accessibilityIdentifier() == "family-i" })
        let beta = try XCTUnwrap(buttons.first { $0.accessibilityIdentifier() == "family-o" })
        let focusedBorder = alpha.layer?.borderColor
        present(.highlight(.branch("o")))
        XCTAssertEqual(beta.layer?.borderColor, focusedBorder)
        XCTAssertEqual(beta.accessibilityValue() as? String, "Selected")
        XCTAssertEqual(alpha.accessibilityValue() as? String, "")
        XCTAssertEqual(targetRows(presenter).map { $0.accessibilityIdentifier() }, ["target-oj"])

        present(.prefix("i"))
        let first = try row("ij", in: presenter)
        present(.next)
        XCTAssertEqual(first.accessibilityValue() as? String, "")
        XCTAssertEqual(try row("ik", in: presenter).accessibilityValue() as? String, "Selected")
        XCTAssertEqual(alpha.accessibilityValue() as? String, "Selected")

        present(.beginSearch)
        for target in [snapshot.windows[0], snapshot.tabs[0], snapshot.windows[1], snapshot.windows[2]] {
            present(.highlight(.target(target.id)))
            let isAlpha = target.groupOwner == snapshot.apps[0].id.process
            XCTAssertEqual(alpha.accessibilityValue() as? String, isAlpha ? "Selected" : "")
            XCTAssertEqual(beta.accessibilityValue() as? String, isAlpha ? "" : "Selected")
            XCTAssertEqual(try row(target.foldAddress, in: presenter).accessibilityValue() as? String, "Selected")
            XCTAssertEqual(targetRows(presenter).count, isAlpha ? 3 : 1)
        }
        snapshot.windows[1].available = false
        state.update(snapshot)
        presenter.present(state, icons: [:], status: "")
        XCTAssertFalse(beta.isEnabled)
        XCTAssertFalse(beta.accessibilityPerformPress())
    }

    private func opened(_ snapshot: CatalogueSnapshot, mode: DisplayMode = .canopy) -> SelectionState {
        var state = SelectionState(); state.configure(mode: mode); state.update(snapshot); state.open()
        return state
    }

    @MainActor func testMinimizedBadgesAcrossEveryLayoutAndLiveRestoration() throws {
        for mode in DisplayMode.allCases {
            for compact in [false, true] {
                for large in [false, true] {
                    var snapshot = fixture(); snapshot.windows[0].minimized = true
                    var state = opened(snapshot, mode: mode)
                    if mode == .fold { _ = state.handle(.highlight(.branch("i"))) }
                    let presenter = SwitcherPresenter(); presenter.previewOnly = true
                    presenter.embedded = compact
                    if compact { presenter.embeddedView.removeFromSuperview() }
                    presenter.previewSize = compact ? CGSize(width: 410, height: 460) : CGSize(width: 900, height: 720)
                    presenter.settings.appearance.scale = large ? .extraLarge : .standard
                    presenter.settings.appearance.source = compact ? .dark : .light
                    presenter.settings.appearance.strongOutlines = large
                    defer { presenter.dismiss() }
                    presenter.present(state, icons: [:], status: "")
                    presenter.embeddedView.layoutSubtreeIfNeeded()
                    let address = mode == .fold || mode == .canopy ? "ij" : "j"
                    let window = try row(address, in: presenter)
                    func badge(in view: NSView) throws -> NSView {
                        try XCTUnwrap(descendants(view).first { $0.identifier?.rawValue == "minimized-indicator" })
                    }
                    let marker = try badge(in: window)
                    XCTAssertFalse(marker.isHidden, mode.rawValue)
                    XCTAssertTrue(window.bounds.contains(marker.frame), "\(mode): \(marker.frame) in \(window.bounds)")
                    XCTAssertTrue(window.accessibilityLabel()?.contains("Minimized") == true)
                    XCTAssertTrue(window.toolTip?.contains("Minimized") == true)
                    for field in window.subviews.compactMap({ $0 as? NSTextField }).filter({ !$0.isHidden }) {
                        XCTAssertFalse(marker.frame.intersects(field.frame), "Badge overlaps text in \(mode): \(field.stringValue)")
                    }
                    var group: NSView?
                    if mode == .fold {
                        group = descendants(presenter.embeddedView).first { $0.accessibilityIdentifier() == "family-i" }
                    }
                    if let group {
                        XCTAssertFalse(try badge(in: group).isHidden)
                        XCTAssertTrue(group.accessibilityLabel()?.contains("Contains minimized windows") == true)
                        XCTAssertTrue(group.bounds.contains(try badge(in: group).frame))
                    }
                    snapshot.windows[0].minimized = false
                    state.update(snapshot); presenter.present(state, icons: [:], status: "")
                    XCTAssertTrue(try row(address, in: presenter) === window)
                    XCTAssertTrue(marker.isHidden, "Restore must clear reused row badge in \(mode)")
                    XCTAssertFalse(window.accessibilityLabel()?.contains("Minimized") == true)
                    if let group { XCTAssertTrue(try badge(in: group).isHidden) }

                    snapshot.windows[0].minimized = true
                    state.update(snapshot); _ = state.handle(.beginSearch); _ = state.handle(.query("Alpha one"))
                    presenter.present(state, icons: [:], status: "")
                    XCTAssertFalse(try badge(in: row(address, in: presenter)).isHidden, "Search retains state in \(mode)")
                }
            }
        }
    }

    @MainActor func testPreparationStaysHiddenAndPreparedRowsChooseThePresentedSession() async throws {
        let snapshot = fixture(), presenter = presenter()
        defer { presenter.dismiss() }
        let panel = try XCTUnwrap(presenter.embeddedView.window)
        let visibleBefore = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
        var surfaces: [[CGRect]] = [], choices: [(TargetID, UInt64)] = []
        presenter.onSurfaces = { surfaces.append($0) }
        presenter.onChoose = { choices.append(($0, $1)) }

        let preparation = try XCTUnwrap(presenter.prepare(snapshot, icons: [:]))
        await preparation.value

        XCTAssertFalse(panel.isVisible)
        XCTAssertEqual(Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init)), visibleBefore)
        XCTAssertTrue(surfaces.isEmpty, "Preparing must not publish interactive surfaces.")
        XCTAssertTrue(choices.isEmpty)

        presenter.previewOnly = true
        let state = opened(snapshot)
        presenter.present(state, icons: [:], status: "")
        XCTAssertEqual(Set(targetRows(presenter).map { $0.accessibilityIdentifier() }), ["target-ij", "target-ik", "target-il", "target-oj"])
        XCTAssertTrue(try row("ij", in: presenter).accessibilityPerformPress())
        XCTAssertEqual(choices.map(\.0), [snapshot.windows[0].id])
        XCTAssertEqual(choices.map(\.1), [state.session])
        XCTAssertFalse(panel.isVisible)
    }

    @MainActor func testReopeningRetainsRowsAndRoutesThemToTheNewSession() throws {
        let snapshot = fixture(), presenter = presenter()
        presenter.previewOnly = true
        defer { presenter.dismiss() }
        var state = opened(snapshot), choices: [(TargetID, UInt64)] = []
        presenter.onChoose = { choices.append(($0, $1)) }
        presenter.present(state, icons: [:], status: "")
        let original = try row("ij", in: presenter), parent = try XCTUnwrap(original.superview)
        XCTAssertTrue(original.accessibilityPerformPress())
        let firstSession = state.session

        _ = state.handle(.next)
        presenter.present(state, icons: [:], status: "")
        XCTAssertTrue(try row("ij", in: presenter) === original)
        XCTAssertTrue(original.superview === parent)
        presenter.dismiss()
        XCTAssertTrue(original.superview === parent)

        state.cancel(); state.open()
        presenter.present(state, icons: [:], status: "")
        XCTAssertNotEqual(state.session, firstSession)
        XCTAssertTrue(try row("ij", in: presenter) === original)
        XCTAssertTrue(original.superview === parent)
        XCTAssertTrue(original.accessibilityPerformPress())
        XCTAssertEqual(choices.map(\.0), [snapshot.windows[0].id, snapshot.windows[0].id])
        XCTAssertEqual(choices.map(\.1), [firstSession, state.session])
    }

    @MainActor func testReusedRowsUpdateMetadataAvailabilityAndSearchMembership() throws {
        var snapshot = fixture(), state = opened(snapshot)
        let presenter = presenter(); presenter.previewOnly = true
        defer { presenter.dismiss() }
        presenter.present(state, icons: [:], status: "")
        let original = try row("ij", in: presenter)

        snapshot.windows[0].title = "Renamed Alpha"
        snapshot.windows[0].available = false
        state.update(snapshot)
        presenter.present(state, icons: [:], status: "")
        XCTAssertTrue(try row("ij", in: presenter) === original)
        XCTAssertNotNil(try field("Renamed Alpha", in: original))
        XCTAssertFalse(original.isEnabled)
        XCTAssertFalse(original.accessibilityPerformPress())
        XCTAssertTrue(original.toolTip?.contains("Renamed Alpha") == true)

        _ = state.handle(.beginSearch); _ = state.handle(.query("Beta"))
        presenter.present(state, icons: [:], status: "")
        XCTAssertEqual(targetRows(presenter).map { $0.accessibilityIdentifier() }, ["target-oj"])
        XCTAssertNil(original.superview)

        _ = state.handle(.escape)
        presenter.present(state, icons: [:], status: "")
        XCTAssertTrue(try row("ij", in: presenter) === original)
        XCTAssertFalse(original.isEnabled)
        snapshot.windows[0].available = true
        state.update(snapshot)
        presenter.present(state, icons: [:], status: "")
        XCTAssertTrue(original.isEnabled)
    }

    @MainActor func testReusedRowsRefreshAppearanceAndLayoutWhenModeChanges() throws {
        let snapshot = fixture(), presenter = presenter()
        presenter.previewOnly = true
        defer { presenter.dismiss() }
        var state = opened(snapshot)
        presenter.present(state, icons: [:], status: "")
        presenter.embeddedView.layoutSubtreeIfNeeded()
        let original = try row("ij", in: presenter), heading = try field("Alpha one", in: original)
        let listTextX = heading.frame.minX, listHeight = original.frame.height
        let lightColor = try XCTUnwrap(heading.textColor).rgb.hex

        presenter.settings.appearance.source = .dark
        presenter.present(state, icons: [:], status: "")
        XCTAssertTrue(try row("ij", in: presenter) === original)
        XCTAssertNotEqual(try XCTUnwrap(heading.textColor).rgb.hex, lightColor)

        state.configure(mode: .canopy)
        presenter.present(state, icons: [:], status: "")
        presenter.embeddedView.layoutSubtreeIfNeeded()
        XCTAssertTrue(try row("ij", in: presenter) === original)
        XCTAssertEqual(original.frame.height, listHeight)
        XCTAssertEqual(heading.frame.minX, listTextX)
    }

    @MainActor func testPresentationCancelsPendingPreparationWithoutRestoringStaleContent() async throws {
        var snapshot = fixture()
        let presenter = presenter()
        defer { presenter.dismiss() }
        let preparation = try XCTUnwrap(presenter.prepare(snapshot, icons: [:]))
        snapshot.windows[0].title = "Latest Alpha"
        let state = opened(snapshot)
        presenter.previewOnly = true
        presenter.present(state, icons: [:], status: "")
        let current = try row("ij", in: presenter)

        await preparation.value

        XCTAssertTrue(try row("ij", in: presenter) === current)
        XCTAssertNotNil(try field("Latest Alpha", in: current))
        XCTAssertFalse(presenter.embeddedView.window?.isVisible ?? true)
    }

    @MainActor func testHiddenPreparationPreservesRetainedSelectionAndCardStyling() async throws {
        var snapshot = fixture()
        let presenter = presenter(); presenter.previewOnly = true
        presenter.settings.mode = .beacons
        defer { presenter.dismiss() }
        let state = opened(snapshot, mode: .beacons)
        presenter.present(state, icons: [:], status: "")
        let selected = try row("k", in: presenter)
        XCTAssertEqual(selected.accessibilityValue() as? String, "Selected")
        let border = selected.layer?.borderWidth, fill = selected.layer?.backgroundColor
        let parent = selected.superview, frame = selected.frame
        presenter.dismiss()

        snapshot.windows[1].title = "Renamed while hidden"
        await presenter.prepare(snapshot, icons: [:])?.value

        XCTAssertTrue(selected.superview === parent)
        XCTAssertEqual(selected.frame, frame)
        XCTAssertEqual(selected.accessibilityValue() as? String, "Selected")
        XCTAssertEqual(selected.layer?.borderWidth, border)
        XCTAssertEqual(selected.layer?.backgroundColor, fill)
        XCTAssertNotNil(try field("Renamed while hidden", in: selected))
        XCTAssertFalse(presenter.embeddedView.window?.isVisible ?? true)
    }

    @MainActor func testCatalogueUpdatesSharePreparationAndConsumeLatestMetadata() async throws {
        var snapshot = fixture()
        let presenter = presenter(); presenter.previewOnly = true
        defer { presenter.dismiss() }
        presenter.present(opened(snapshot), icons: [:], status: "")
        let retained = try row("ij", in: presenter)
        presenter.dismiss()

        snapshot.windows[0].title = "Earlier title"
        let first = try XCTUnwrap(presenter.prepare(snapshot, icons: [:]))
        snapshot.windows[0].title = "Latest hidden title"
        snapshot.windows[0].available = false
        _ = presenter.prepare(snapshot, icons: [:])
        XCTAssertFalse(first.isCancelled, "Updates must not restart the preparation delay.")
        await first.value

        XCTAssertNotNil(try field("Latest hidden title", in: retained))
        XCTAssertFalse(retained.isEnabled)
        XCTAssertFalse(presenter.embeddedView.window?.isVisible ?? true)
    }

    @MainActor func testSettingsChangeCancelsCoalescedPreparation() async throws {
        var snapshot = fixture()
        let presenter = presenter(); presenter.previewOnly = true
        defer { presenter.dismiss() }
        let pending = try XCTUnwrap(presenter.prepare(snapshot, icons: [:]))
        snapshot.windows[0].title = "Queued title"
        _ = presenter.prepare(snapshot, icons: [:])
        presenter.settings.mode = .beacons
        XCTAssertTrue(pending.isCancelled)
        await pending.value
        await presenter.prepare(snapshot, icons: [:])?.value
        presenter.present(opened(snapshot, mode: .beacons), icons: [:], status: "")
        XCTAssertNotNil(try field("Queued title", in: row("j", in: presenter)))
    }
}
