import XCTest
@testable import TrainerCore

final class RequestInteractionTests: XCTestCase {
    func testRequestInteraction() {
        typealias Interaction = TrainerRequestInteraction
        XCTAssertTrue(
            Interaction.barrier.blocksFollowingAction
                && Interaction.repeatableAction.blocksFollowingAction
                && !Interaction.queuedEdit.blocksFollowingAction
                && !Interaction.observation.blocksFollowingAction,
            "request reservation policy changed"
        )

        for active: Interaction in [.queuedEdit, .observation] {
            XCTAssertTrue(
                Interaction.permitsFollowingAction(busy: true, blockingRequests: 0, active: active)
                    && !Interaction.permitsFollowingAction(busy: true, blockingRequests: 0, active: active, waitingForObservation: true)
                    && !Interaction.permitsFollowingAction(busy: true, blockingRequests: 1, active: active),
                "a permitted follower bypassed its dependency or a queued barrier: \(active)"
            )
        }
        XCTAssertTrue(
            Interaction.permitsFollowingAction(busy: false, blockingRequests: 0, active: nil)
                && !Interaction.permitsFollowingAction(busy: true, blockingRequests: 0, active: nil)
                && !Interaction.permitsFollowingAction(busy: false, blockingRequests: 0, active: nil, waitingForObservation: true)
                && !Interaction.permitsFollowingAction(busy: false, blockingRequests: 1, active: nil)
                && !Interaction.permitsFollowingAction(busy: true, blockingRequests: 0, active: .barrier),
            "idle, pending, unclassified busy or barrier admission changed"
        )
        // Both flavours reserve the normal action lane. Only an explicitly
        // admitted repeatable action may follow a queue consisting wholly of
        // repeatables. Pending barriers count even during an earlier read.
        XCTAssertTrue(Interaction.permitsRepeatableAction(busy: false, blockingRequests: 0, repeatableRequests: 0, active: nil))
        XCTAssertTrue(Interaction.permitsRepeatableAction(busy: true, blockingRequests: 2, repeatableRequests: 2, active: .repeatableAction))
        XCTAssertTrue(Interaction.permitsRepeatableAction(busy: true, blockingRequests: 1, repeatableRequests: 1, active: .observation))
        XCTAssertFalse(Interaction.permitsRepeatableAction(busy: true, blockingRequests: 2, repeatableRequests: 1, active: .repeatableAction))
        XCTAssertFalse(Interaction.permitsRepeatableAction(busy: true, blockingRequests: 1, repeatableRequests: 0, active: .queuedEdit))
        XCTAssertFalse(Interaction.permitsRepeatableAction(busy: true, blockingRequests: 1, repeatableRequests: 1, active: .barrier))
        XCTAssertFalse(Interaction.permitsRepeatableAction(busy: true, blockingRequests: 0, repeatableRequests: 0, active: .barrier))
        XCTAssertFalse(Interaction.permitsFollowingAction(busy: true, blockingRequests: 0, active: .repeatableAction))
        print("backend_request_interaction_ok")
    }
}
