import XCTest
@testable import Tabnax
import TabnaxCore

final class BrowserPerformanceTests: XCTestCase {
    @MainActor func testAcknowledgedLargeFramesApplyBackpressureAndReportRejectedWrites() async {
        var descriptors = [Int32](repeating: -1, count: 2)
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors), 0)
        let peer = BrowserPeer(descriptors[0]), reader = descriptors[1]
        defer { peer.close(); Darwin.close(reader) }
        let complete = expectation(description: "Every large frame arrived intact")
        let intact = Locked(true)
        Thread.detachNewThread {
            for index in 0..<12 {
                guard let received = BrowserWire.read(from: reader) else { intact.withValue { $0 = false }; break }
                if received != Data(repeating: UInt8(index), count: 900_000) { intact.withValue { $0 = false } }
            }
            complete.fulfill()
        }
        for index in 0..<12 {
            let written = await peer.sendAndWait(Data(repeating: UInt8(index), count: 900_000))
            XCTAssertTrue(written, "Awaiting each frame prevents the eight-write queue from overflowing")
            if !written { peer.close(); break }
        }
        await fulfillment(of: [complete], timeout: 3)
        XCTAssertTrue(intact.withValue { $0 })
        let oversized = await peer.sendAndWait(Data(count: 1_048_577))
        XCTAssertFalse(oversized)
        peer.close()
        let closed = await peer.sendAndWait(Data([1]))
        XCTAssertFalse(closed)
    }

    @MainActor func testUnchangedTabsReuseSearchMetadataWhileChangedTitlesAndRoutesRefresh() {
        let catalogue = BrowserCatalogue(observesSystem: false)
        var tabs = (0..<1000).map { BrowserTabRecord(id: String($0), window: "1", title: "Title \($0)") }
        catalogue.seedForTesting(.chrome, tabs: tabs)
        let initial = catalogue.searchMetadataBuildsForTesting
        for _ in 0..<10 { catalogue.updateTabsForTesting(.chrome, tabs: tabs) }
        XCTAssertEqual(catalogue.searchMetadataBuildsForTesting, initial)
        tabs[500].active = true
        catalogue.updateTabsForTesting(.chrome, tabs: tabs)
        XCTAssertEqual(catalogue.searchMetadataBuildsForTesting, initial)
        tabs[500].title = "Renamed"
        catalogue.updateTabsForTesting(.chrome, tabs: tabs)
        XCTAssertEqual(catalogue.searchMetadataBuildsForTesting, initial + 1)
        let target = catalogue.targets[500]
        XCTAssertEqual(target.title, "Renamed")
        XCTAssertEqual(catalogue.tabForTesting(target.id)?.active, true)
    }

    @MainActor func testCompanionPublishesOnlyACompleteChunkedSnapshot() throws {
        var descriptors = [Int32](repeating: -1, count: 2)
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors), 0)
        let peer = BrowserPeer(descriptors[0])
        defer { peer.close(); Darwin.close(descriptors[1]) }
        let catalogue = BrowserCatalogue(observesSystem: false), connection = UUID().uuidString, snapshot = UUID().uuidString
        catalogue.receiveForTesting(.init(kind: "hello", connection: connection, browser: .firefox), peer: peer)
        var changes = 0; catalogue.onChange = { changes += 1 }
        let a = BrowserTabRecord(id: "1", window: "1", title: "First")
        let b = BrowserTabRecord(id: "2", window: "1", title: "Second")
        catalogue.receiveForTesting(.init(kind: "snapshot", connection: connection, tabs: [a], browser: .firefox, snapshotID: snapshot, part: 0, parts: 2), peer: peer)
        XCTAssertTrue(catalogue.targets.isEmpty); XCTAssertEqual(changes, 0)
        catalogue.receiveForTesting(.init(kind: "snapshot", connection: connection, tabs: [b], browser: .firefox, snapshotID: snapshot, part: 1, parts: 2), peer: peer)
        XCTAssertEqual(catalogue.targets.map(\.title), ["First", "Second"]); XCTAssertEqual(changes, 1)
    }

    @MainActor func testIdenticalRefreshesDoNotRepublishTargets() {
        let catalogue = BrowserCatalogue(observesSystem:false)
        let tabs = [BrowserTabRecord(id:"1",window:"1",title:"Example")]
        catalogue.seedForTesting(.chrome,tabs:tabs)
        let original = catalogue.targets
        var changes = 0
        catalogue.onChange = { changes += 1 }

        catalogue.refresh()
        catalogue.refreshForOpening()
        catalogue.updateTabsForTesting(.chrome,tabs:tabs)

        XCTAssertEqual(changes,0)
        XCTAssertEqual(catalogue.targets,original)
    }

    @MainActor func testStatusOnlyChangesDoNotRepublishTargets() {
        let catalogue = BrowserCatalogue(observesSystem:false)
        catalogue.seedForTesting(.chrome,tabs:[])
        var changes = 0, statusChanges = 0
        catalogue.onChange = { changes += 1 }
        catalogue.onStatusChange = { statusChanges += 1 }

        catalogue.permissionForTesting(-1743,browser:.chrome)
        catalogue.permissionForTesting(-1743,browser:.chrome)
        XCTAssertEqual(catalogue.status[.chrome],"Automation approval required")
        XCTAssertEqual(statusChanges,1)
        catalogue.permissionForTesting(0,browser:.chrome)

        XCTAssertEqual(statusChanges,2)
        XCTAssertEqual(changes,0)
        XCTAssertTrue(catalogue.targets.isEmpty)
    }

    @MainActor func testRouteMetadataStaysCurrentWithoutRemappingUnchangedTargets() throws {
        let catalogue = BrowserCatalogue(observesSystem:false)
        var tab = BrowserTabRecord(id:"1",window:"1",title:"Example",group:"Research")
        catalogue.seedForTesting(.chrome,tabs:[tab])
        let original = try XCTUnwrap(catalogue.targets.first)
        var changes = 0
        catalogue.onChange = { changes += 1 }

        // Moving a grouped tab keeps its displayed group/name but changes the
        // window that the focus request must address.
        tab.window = "2"
        catalogue.updateTabsForTesting(.chrome,tabs:[tab])
        XCTAssertEqual(changes,0)
        XCTAssertEqual(catalogue.targets,[original])
        XCTAssertEqual(catalogue.tabForTesting(original.id)?.window,"2")

        tab.title = "Updated title"
        catalogue.updateTabsForTesting(.chrome,tabs:[tab])
        XCTAssertEqual(changes,1)
        XCTAssertEqual(catalogue.targets.first?.id,original.id)
        XCTAssertEqual(catalogue.targets.first?.title,"Updated title")

        catalogue.updateTabsForTesting(.chrome,tabs:[])
        XCTAssertEqual(changes,2)
        XCTAssertTrue(catalogue.targets.isEmpty)
        XCTAssertFalse(catalogue.owns(original.id))
    }

    @MainActor func testActivationOnlyRepublishesWhenRangeEligibilityChanges() {
        let catalogue = BrowserCatalogue(observesSystem:false)
        catalogue.seedForTesting(.chrome,tabs:[.init(id:"1",window:"1",title:"Example")])
        let identities = catalogue.targets.map(\.id)
        var changes = 0
        catalogue.onChange = { changes += 1 }

        catalogue.activateBrowserForTesting(.chrome)
        catalogue.activateBrowserForTesting(.safari)
        XCTAssertEqual(changes,0,"The all-browser range does not depend on the foreground app.")

        var preferences = BrowserPreferences()
        preferences.range = .activeBrowser
        catalogue.configure(preferences)
        XCTAssertEqual(changes,1)
        XCTAssertTrue(catalogue.targets.allSatisfy(\.excluded))
        catalogue.activateBrowserForTesting(.chrome)
        XCTAssertEqual(changes,2)
        XCTAssertTrue(catalogue.targets.allSatisfy(\.available))
        catalogue.activateBrowserForTesting(.chrome)
        XCTAssertEqual(changes,2)

        preferences.enabled = false
        catalogue.configure(preferences)
        XCTAssertEqual(changes,3)
        catalogue.activateBrowserForTesting(.safari)
        catalogue.refreshForOpening()
        XCTAssertEqual(changes,3)
        XCTAssertEqual(catalogue.targets.map(\.id),identities)
        XCTAssertTrue(catalogue.targets.allSatisfy { $0.excluded && !$0.available })

        preferences.enabled = true
        preferences.range = .all
        catalogue.configure(preferences)
        XCTAssertEqual(changes,4)
        XCTAssertEqual(catalogue.targets.map(\.id),identities)
        XCTAssertTrue(catalogue.targets.allSatisfy(\.available))
    }

    @MainActor func testUnchangedActivationStillCancelsAnUnrelatedFocusRequest() {
        let gate = Locked<UInt64>(0)
        let catalogue = BrowserCatalogue(focusGate:gate,observesSystem:false)
        var preferences = BrowserPreferences()
        preferences.enabled = false
        catalogue.configure(preferences)
        catalogue.expectFocusForTesting(.chrome)

        // Both old and new activeBrowser are nil, and browser tabs are disabled.
        catalogue.activateBrowserForTesting(nil)

        XCTAssertEqual(gate.withValue { $0 },1)
        catalogue.activateBrowserForTesting(nil)
        XCTAssertEqual(gate.withValue { $0 },1,"The completed cancellation must not repeat.")
    }
}
