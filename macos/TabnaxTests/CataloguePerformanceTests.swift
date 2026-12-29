import XCTest
import AppKit
import ApplicationServices
@testable import Tabnax
import TabnaxCore

final class CataloguePerformanceTests: XCTestCase {
    @MainActor func testRegistrationRetriesOnlyTransientFailuresAndPreservesSuccessfulSiblings() async {
        let queue = workerQueue(), id = TargetID(process: UUID(), window: UUID())
        var callbacks: [@MainActor () -> Void] = []
        let retry = expectation(description: "Transient failure schedules a retry")
        let retried = expectation(description: "Title registered on retry")
        let calls = Locked([String:Int]())
        let registrar = CatalogueObserverRegistrar(workers: queue) { delay, action in
            XCTAssertEqual(delay, 0.25); callbacks.append(action); retry.fulfill()
        }
        let add: @Sendable (String) -> AXError = { name in
            let count = calls.withValue { $0[name, default: 0] += 1; return $0[name]! }
            if name == "title" && count == 1 { return .cannotComplete }
            if name == "title" { retried.fulfill() }
            return name == "unsupported" ? .notificationUnsupported : .success
        }
        registrar.register(id: id, names: ["move", "title", "unsupported"], add: add)
        await fulfillment(of: [retry], timeout: 3)
        callbacks.removeFirst()()
        await fulfillment(of: [retried], timeout: 3)
        registrar.register(id: id, names: ["move", "title", "unsupported"], add: add)
        XCTAssertEqual(calls.withValue { $0 }, ["move": 1, "title": 2, "unsupported": 1])
    }

    @MainActor func testRegistrationDestructionAndResetCancelQueuedRetries() async {
        for reset in [false, true] {
            var callbacks: [@MainActor () -> Void] = []
            let retry = expectation(description: "Retry queued")
            let calls = Locked(0), id = TargetID(process: UUID(), window: UUID())
            let registrar = CatalogueObserverRegistrar(workers: workerQueue()) { _, action in callbacks.append(action); retry.fulfill() }
            registrar.register(id: id, names: ["title"]) { _ in calls.withValue { $0 += 1 }; return .cannotComplete }
            await fulfillment(of: [retry], timeout: 3)
            if reset { registrar.reset() } else { registrar.invalidate(id) }
            callbacks.forEach { $0() }
            XCTAssertEqual(calls.withValue { $0 }, 1)
        }
    }

    @MainActor func testRetiringAWindowThenItsProcessOnlyCancelsTheirOwnRegistrations() async {
        let process = UUID(), queue = workerQueue()
        let app = TargetID(process: process)
        let closed = TargetID(process: process, window: UUID())
        let sibling = TargetID(process: process, window: UUID())
        let other = TargetID(process: UUID(), window: UUID())
        let ids = [app, closed, sibling, other]
        var retries: [@MainActor () -> Void] = []
        let pending = expectation(description: "One pending retry per target")
        pending.expectedFulfillmentCount = ids.count
        let registrar = CatalogueObserverRegistrar(workers: queue) { _, action in
            retries.append(action); pending.fulfill()
        }
        let calls = Locked([TargetID: Int]())
        for id in ids {
            registrar.register(id: id, names: ["title"]) { _ in
                calls.withValue { $0[id, default: 0] += 1; return $0[id] == 1 ? .cannotComplete : .success }
            }
        }
        await fulfillment(of: [pending], timeout: 3)
        registrar.invalidate(closed)
        let replacements = Locked([TargetID]())
        for id in ids {
            registrar.register(id: id, names: ["title"]) { _ in
                replacements.withValue { $0.append(id) }; return .success
            }
        }
        let registered = expectation(description: "Only the retired target needed a new registration")
        queue.addBarrierBlock { registered.fulfill() }
        await fulfillment(of: [registered], timeout: 3)
        XCTAssertEqual(replacements.withValue { $0 }, [closed])

        registrar.invalidate(process: process)
        retries.forEach { $0() }
        let finished = expectation(description: "All registration calls returned")
        queue.addBarrierBlock { finished.fulfill() }
        await fulfillment(of: [finished], timeout: 3)
        XCTAssertEqual(calls.withValue { $0 }, [app: 1, closed: 1, sibling: 1, other: 2])
    }

    @MainActor func testRegistrationTransientRetryBurstIsFinite() async {
        var callbacks: [@MainActor () -> Void] = [], delays: [TimeInterval] = []
        let retries = (1...3).map { expectation(description: "Retry \($0) scheduled") }
        let calls = Locked(0), queue = workerQueue(), lastAttempt = expectation(description: "Last attempt made")
        let registrar = CatalogueObserverRegistrar(workers: queue) { delay, action in
            delays.append(delay); callbacks.append(action)
            if delays.count <= retries.count { retries[delays.count - 1].fulfill() }
        }
        registrar.register(id: TargetID(process: UUID()), names: ["created"]) { _ in
            if calls.withValue({ $0 += 1; return $0 }) == 4 { lastAttempt.fulfill() }
            return .cannotComplete
        }
        for index in retries.indices {
            await fulfillment(of: [retries[index]], timeout: 3)
            guard callbacks.indices.contains(index) else { return }
            callbacks[index]()
        }
        await fulfillment(of: [lastAttempt], timeout: 3)
        // Let the result of the last attempt reach the main actor, where a further retry would be scheduled.
        let finished = expectation(description: "Last attempt finished")
        queue.addBarrierBlock { Task { @MainActor in finished.fulfill() } }
        await fulfillment(of: [finished], timeout: 3)
        XCTAssertEqual(delays, [0.25, 1, 4]); XCTAssertEqual(calls.withValue { $0 }, 4)
    }

    @MainActor func testWakeRecoveryRetriesAfterAnInitiallyIncompleteWindowList() {
        var callbacks: [(TimeInterval, @MainActor () -> Void)] = []
        let recovery = CatalogueRecoveryRefresh { callbacks.append(($0, $1)) }
        var reportedWindows = ["Main display"]
        var cachedWindows = reportedWindows
        recovery.restart { cachedWindows = reportedWindows }
        XCTAssertEqual(callbacks.map(\.0), [0.5, 1.5, 3, 6])
        callbacks[0].1()
        XCTAssertEqual(cachedWindows, ["Main display"])
        reportedWindows.append("External display")
        callbacks[1].1()
        XCTAssertEqual(cachedWindows, reportedWindows)
        XCTAssertEqual(callbacks.count, 4, "Recovery must stop without idle polling")
    }

    @MainActor func testDisplayRecoveryReplacesOlderBurstAndStopCancelsQueuedRefreshes() {
        var callbacks: [@MainActor () -> Void] = []
        let recovery = CatalogueRecoveryRefresh { _, action in callbacks.append(action) }
        var oldReads = 0, newReads = 0
        recovery.restart { oldReads += 1 }
        let old = callbacks; callbacks.removeAll()
        recovery.restart { newReads += 1 }
        old.forEach { $0() }
        XCTAssertEqual(oldReads, 0)
        callbacks[0]()
        XCTAssertEqual(newReads, 1)
        recovery.cancel()
        callbacks.dropFirst().forEach { $0() }
        XCTAssertEqual(newReads, 1)
    }

    private func workerQueue() -> OperationQueue {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        return queue
    }
    private func handle() -> AXHandle {
        AXHandle(AXUIElementCreateApplication(Foundation.ProcessInfo.processInfo.processIdentifier))
    }

    @MainActor func testTitleNotificationsCoalesceBeforeReadingOffMain() async {
        let id = TargetID(process: UUID(), window: UUID()), handle = handle()
        let reads = Locked(0), offMain = Locked(true)
        let reader = CatalogueTitleReader(workers: workerQueue()) { _ in
            reads.withValue { $0 += 1 }; offMain.withValue { $0 = $0 && !Thread.isMainThread }
            return "Latest title"
        }
        let received = expectation(description: "One latest title")
        reader.onRead = { request, title in
            XCTAssertEqual(request.id, id); XCTAssertEqual(title, "Latest title")
            received.fulfill()
        }
        for _ in 0..<20 { reader.enqueue(id: id, pid: 1, handle: handle) }
        await fulfillment(of: [received], timeout: 3)
        XCTAssertEqual(reads.withValue { $0 }, 1)
        XCTAssertTrue(offMain.withValue { $0 })
    }

    @MainActor func testNewTitleNotificationRejectsAnOlderInFlightRead() async {
        let id = TargetID(process: UUID(), window: UUID()), handle = handle()
        let started = expectation(description: "First read is blocked")
        let latest = expectation(description: "Only the replacement title is delivered")
        let release = DispatchSemaphore(value: 0), reads = Locked(0)
        let reader = CatalogueTitleReader(workers: workerQueue()) { _ in
            let index = reads.withValue { $0 += 1; return $0 }
            if index == 1 { started.fulfill(); _ = release.wait(timeout: .now() + 3) }
            return index == 1 ? "Obsolete" : "Newest"
        }
        var titles: [String] = []
        reader.onRead = { _, title in titles.append(title); latest.fulfill() }
        reader.enqueue(id: id, pid: 1, handle: handle)
        await fulfillment(of: [started], timeout: 3)
        for _ in 0..<10 { reader.enqueue(id: id, pid: 1, handle: handle) }
        release.signal()
        await fulfillment(of: [latest], timeout: 3)
        XCTAssertEqual(titles, ["Newest"])
        XCTAssertEqual(reads.withValue { $0 }, 2)
    }

    @MainActor func testResetRejectsOldLifetimeWithoutDiscardingNewReads() async {
        let id = TargetID(process: UUID(), window: UUID()), handle = handle()
        let started = expectation(description: "Old lifetime read started")
        let latest = expectation(description: "New lifetime delivered")
        let release = DispatchSemaphore(value: 0), reads = Locked(0)
        let reader = CatalogueTitleReader(workers: workerQueue()) { _ in
            let index = reads.withValue { $0 += 1; return $0 }
            if index == 1 { started.fulfill(); _ = release.wait(timeout: .now() + 3) }
            return index == 1 ? "Old lifetime" : "New lifetime"
        }
        var titles: [String] = []
        reader.onRead = { _, title in titles.append(title); latest.fulfill() }
        reader.enqueue(id: id, pid: 1, handle: handle)
        await fulfillment(of: [started], timeout: 3)
        reader.reset()
        reader.enqueue(id: id, pid: 1, handle: handle)
        release.signal()
        await fulfillment(of: [latest], timeout: 3)
        XCTAssertEqual(titles, ["New lifetime"])
        XCTAssertEqual(reads.withValue { $0 }, 2)
    }

    @MainActor func testRemovedWindowRejectsItsInFlightTitle() async {
        let removed = TargetID(process: UUID(), window: UUID())
        let live = TargetID(process: UUID(), window: UUID()), handle = handle()
        let started = expectation(description: "Removed window read started")
        let received = expectation(description: "Live window delivered")
        let release = DispatchSemaphore(value: 0), reads = Locked(0)
        let reader = CatalogueTitleReader(workers: workerQueue()) { _ in
            let index = reads.withValue { $0 += 1; return $0 }
            if index == 1 { started.fulfill(); _ = release.wait(timeout: .now() + 3) }
            return "Title"
        }
        var delivered: [TargetID] = []
        reader.onRead = { request, _ in delivered.append(request.id); received.fulfill() }
        reader.enqueue(id: removed, pid: 1, handle: handle)
        await fulfillment(of: [started], timeout: 3)
        reader.invalidate(removed)
        reader.enqueue(id: live, pid: 1, handle: handle)
        release.signal()
        await fulfillment(of: [received], timeout: 3)
        XCTAssertEqual(delivered, [live])
        XCTAssertNil(reader.versions[removed])
    }

    @MainActor func testDiscoveryPreservesOnlyTitlesUpdatedSinceItStarted() {
        let id = TargetID(process: UUID(), window: UUID())
        let original = WindowRecord(id: id, handle: handle(), title: "Discovery title", minimized: false, available: true)
        var current = original; current.title = "Newer notification title"
        let retained = WindowCatalogue.preservingNewerTitles([original], current: [current], startedVersions: [id: 1], currentVersions: [id: 2])
        XCTAssertEqual(retained.first?.title, current.title)
        let accepted = WindowCatalogue.preservingNewerTitles([original], current: [current], startedVersions: [id: 2], currentVersions: [id: 2])
        XCTAssertEqual(accepted.first?.title, original.title)
        XCTAssertTrue(WindowCatalogue.preservingNewerTitles([], current: [current], startedVersions: [id: 1], currentVersions: [id: 2]).isEmpty,
            "Keeping a newer title must never resurrect a window discovery retired.")
    }

    @MainActor func testDiscoveryPublicationsCoalesceAndCancellationAllowsANewBatch() async {
        let batcher = CataloguePublicationBatcher()
        let first = expectation(description: "One publication for a burst")
        var publications = 0
        for _ in 0..<20 { batcher.schedule { publications += 1; first.fulfill() } }
        XCTAssertTrue(batcher.scheduled)
        await fulfillment(of: [first], timeout: 3)
        XCTAssertFalse(batcher.scheduled)
        XCTAssertEqual(publications, 1)

        batcher.schedule { XCTFail("An immediate update must cancel the obsolete publication") }
        batcher.cancel()
        XCTAssertFalse(batcher.scheduled)
        let replacement = expectation(description: "New publication remains scheduled")
        batcher.schedule { publications += 1; replacement.fulfill() }
        await fulfillment(of: [replacement], timeout: 3)
        XCTAssertEqual(publications, 2)
    }

    func testOnlyRecencyChangesCanSkipTargetPublication() {
        let process = UUID()
        let app = Target(id: TargetID(process: process), app: "Editor", title: "Editor")
        let window = Target(id: TargetID(process: process, window: UUID()), app: "Editor", title: "Draft", address: "j")
        let original = CatalogueSnapshot(revision: 1, windows: [window], apps: [app], allocated: ["j"])
        var next = original
        next.revision += 1
        XCTAssertEqual(WindowCatalogue.change(from: nil, to: next), .targets)
        XCTAssertEqual(WindowCatalogue.change(from: original, to: next), .unchanged)
        next.history.observe(window.id)
        XCTAssertEqual(WindowCatalogue.change(from: original, to: next), .history)

        // A simultaneous metadata or availability change must still refresh eligibility,
        // the focus registry and the switcher's visible rows.
        let edits: [(inout CatalogueSnapshot) -> Void] = [
            { $0.windows[0].title = "Excluded title" },
            { $0.windows[0].available = false },
            { $0.windows[0].minimized = true },
            { $0.windows[0].onScreen = true },
            { $0.windows[0].bounds = CGRect(x: 0, y: 0, width: 640, height: 480) },
            { $0.apps[0].hidden = true },
            { $0.allocated.insert("k") },
            { $0.windows.removeAll() }
        ]
        for edit in edits {
            var changed = next
            edit(&changed)
            XCTAssertEqual(WindowCatalogue.change(from: original, to: changed), .targets)
        }
    }

    func testRefreshPrioritizesForegroundThenRecentLifetimesAndDeduplicatesProcesses() {
        let first = UUID(), second = UUID(), third = UUID(), oldLifetime = UUID()
        var history = FocusHistory()
        history.observe(TargetID(process: oldLifetime, window: UUID()))
        history.observe(TargetID(process: first, window: UUID()))
        history.observe(TargetID(process: second, window: UUID()))
        history.observe(TargetID(process: second, window: UUID()))
        let processes: [pid_t: UUID] = [10: first, 20: second, 30: third, 5: UUID()]
        XCTAssertEqual(WindowCatalogue.refreshOrder(processes: processes, frontmostPID: 30, history: history), [30, 20, 10, 5])
        XCTAssertEqual(WindowCatalogue.refreshOrder(processes: processes, frontmostPID: 20, history: history), [20, 10, 5, 30])
        XCTAssertEqual(WindowCatalogue.refreshOrder(processes: processes, frontmostPID: 999, history: .init()), [5, 10, 20, 30])
    }
}
