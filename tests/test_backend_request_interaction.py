"""Run the isolated Core request-admission value contract on both platforms."""

MGT_PLATFORM = "both"

from pathlib import Path
from tempfile import TemporaryDirectory

from offline_xctest import run_offline_xctest
from offline_xctest_regression import verify_offline_xctest_graph_and_runner
from swift_fixture_layout import portable_runtime_core_module

ROOT = Path(__file__).resolve().parents[1]

CASE = r"""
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
"""


if __name__ == "__main__":
    verify_offline_xctest_graph_and_runner()
    with TemporaryDirectory(prefix="mgt-backend-request-interaction-") as scratch:
        case = Path(scratch) / "RequestInteractionTests.swift"
        case.write_text(CASE)
        run_offline_xctest(
            "backend_request_interaction",
            modules=[portable_runtime_core_module(ROOT)],
            support_flags=("-swift-version", "6", "-strict-concurrency=complete"),
            test_sources=[case],
            methods=["testRequestInteraction"],
            cwd=ROOT,
        )
