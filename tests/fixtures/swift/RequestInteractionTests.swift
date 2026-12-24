
import XCTest

final class FixtureContracts: XCTestCase {
    func testRequestInteraction() {
        typealias Interaction = TrainerRequestInteraction
        XCTAssertTrue(
            Interaction.barrier.blocksFollowingAction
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
        print("backend_request_interaction_ok")
    }
}
