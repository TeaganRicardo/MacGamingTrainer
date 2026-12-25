import Foundation
import XCTest
@testable import TrainerCore

final class HostStateTests: XCTestCase {
    func testRefreshRequiresPendingAvailableIdleSession() {
        func canRefresh(pending: Bool = true, connected: Bool = true, available: Bool = true,
                        busy: Bool = false, exiting: Bool = false) -> Bool {
            TrainerDeferredRefreshGate.shouldConsume(pending: pending, connected: connected,
                backendAvailable: available, busy: busy, exiting: exiting)
        }
        XCTAssertTrue(canRefresh())
        XCTAssertFalse(canRefresh(pending: false))
        XCTAssertFalse(canRefresh(connected: false))
        XCTAssertFalse(canRefresh(available: false))
        XCTAssertFalse(canRefresh(busy: true))
        XCTAssertFalse(canRefresh(exiting: true))
    }

    func testSettlingNewestRevealsEarlierQueuedChoice() {
        var queue = TrainerDesiredIntents(acknowledged: false)
        XCTAssertFalse(queue.visible)
        XCTAssertTrue(queue.pending.isEmpty)
        let first = UUID(), second = UUID()
        queue.enqueue(.init(id: first, value: true))
        queue.enqueue(.init(id: second, value: false))
        XCTAssertFalse(queue.visible)

        XCTAssertTrue(queue.settle(second))
        XCTAssertTrue(queue.visible)
        XCTAssertEqual(queue.pending.map(\.id), [first])
        XCTAssertFalse(queue.settle(second))

        queue.acknowledged = true
        XCTAssertTrue(queue.settle(first))
        XCTAssertTrue(queue.pending.isEmpty)
        XCTAssertTrue(queue.visible)
    }

    func testSettlingOneControlDoesNotChangeAnother() {
        var flags: [String: TrainerDesiredIntents<Bool>] = [:]
        let older = TrainerDesiredIntents.enqueue(true, in: &flags["a"], acknowledged: false)
        let newer = TrainerDesiredIntents.enqueue(false, in: &flags["a"], acknowledged: false)
        let other = TrainerDesiredIntents.enqueue(true, in: &flags["b"], acknowledged: false)
        XCTAssertEqual(Set([older, newer, other]).count, 3)

        flags["a"]?.acknowledged = true
        XCTAssertEqual(TrainerDesiredIntents.settle(older, in: &flags["a"]), false)
        XCTAssertNil(TrainerDesiredIntents.settle(older, in: &flags["a"]))
        XCTAssertNil(TrainerDesiredIntents.settle(other, in: &flags["a"]))
        XCTAssertEqual(TrainerDesiredIntents.settle(newer, in: &flags["a"]), true)
        XCTAssertNil(flags["a"])
        XCTAssertEqual(flags["b"]?.visible, true)
    }

    func testRetiredSessionCannotSettleNewQueue() {
        var queue: TrainerDesiredIntents<Double>?
        let retired = TrainerDesiredIntents.enqueue(1.75, in: &queue, acknowledged: 1.0)
        queue = nil
        let fresh = TrainerDesiredIntents.enqueue(2.25, in: &queue, acknowledged: 1.0)
        XCTAssertNil(TrainerDesiredIntents.settle(retired, in: &queue))
        XCTAssertEqual(queue?.visible, 2.25)
        queue?.acknowledged = 2.0
        XCTAssertEqual(TrainerDesiredIntents.settle(fresh, in: &queue), 2.0)
        XCTAssertNil(queue)
    }

    func testSettlingReservedIDReturnsAcknowledgedValue() {
        var queue: TrainerDesiredIntents<Int>?
        let reserved = UUID()
        TrainerDesiredIntents.enqueue(12, in: &queue, acknowledged: 3, id: reserved)
        XCTAssertEqual(TrainerDesiredIntents.settle(reserved, in: &queue), 3)
        XCTAssertNil(queue)
    }

    func testGameProgramMatchesInsideAnAppBundleInItsFolder() {
        func matches(_ path: String, suffix: String = "Sample Game/sample") -> Bool {
            TrainerTargetExecutable("/Library/" + path).matches(suffix: suffix, bundleID: "")
        }
        let bundled = "Sample Game/Sample Game.app/Contents/MacOS/sample"
        XCTAssertTrue(matches("Sample Game/sample"))
        XCTAssertTrue(matches(bundled))
        XCTAssertTrue(matches(bundled, suffix: bundled))
        XCTAssertFalse(matches("Sample Game/sample", suffix: bundled))
        XCTAssertFalse(matches("Other Game/Sample Game.app/Contents/MacOS/sample"))
        XCTAssertFalse(matches("Sample Game/Sample Game.app/Contents/MacOS/launcher"))
        XCTAssertFalse(matches("Sample Game/tools/sample"))
        for path in ["Sample Game/sample", bundled] {
            XCTAssertEqual(TrainerTargetExecutable("/Library/" + path).folder.path, "/Library/Sample Game")
        }
    }

    @MainActor
    func testOneLaunchUntilTheGameAppears() {
        let launch = TrainerGameLaunch(limit: .seconds(60))
        XCTAssertTrue(launch.begin())
        XCTAssertFalse(launch.begin(), "a launch in flight was sent twice")
        launch.finish(success: true)
        XCTAssertTrue(launch.isPending && !launch.isSending)
        XCTAssertFalse(launch.begin(), "Steam accepted the open, but the game is not visible yet")
        launch.gameAppeared()
        XCTAssertFalse(launch.isPending)

        XCTAssertTrue(launch.begin(), "the game closed, so this is a new launch")
        launch.finish(success: false)
        XCTAssertFalse(launch.isPending, "a refused launch can be retried at once")

        // The game can appear before Steam's acknowledgement.
        XCTAssertTrue(launch.begin())
        launch.gameAppeared()
        launch.gameAppeared()
        XCTAssertFalse(launch.begin(), "the original request is still in flight")
        launch.finish(success: true)
        XCTAssertFalse(launch.isPending)
        launch.finish(success: true)
        XCTAssertFalse(launch.isPending, "a late completion started a wait")
    }

    @MainActor
    func testLaunchCanBeRetriedWhenNoGameAppears() async throws {
        var expirations = 0
        let launch = TrainerGameLaunch(limit: .milliseconds(20), expired: { expirations += 1 })
        XCTAssertTrue(launch.begin())
        launch.finish(success: true)
        for _ in 0..<500 where launch.isPending { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(launch.isPending)
        XCTAssertEqual(expirations, 1)
        XCTAssertTrue(launch.begin())
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertTrue(launch.isSending, "a finished wait ended a later launch")
    }
}
