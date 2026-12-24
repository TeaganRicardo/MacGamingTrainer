
import Foundation
import XCTest

final class FixtureContracts: XCTestCase {
    func testOneShotWorldRouteFlags() throws {
        let door = "exit:1:2:3:4:5"
        let actions: [(String, String, [String: String])] = [
            ("apply_world_exit", "world-exit-apply", ["doorToken": door, "room": "combat", "reward": "WeaponUpgrade"]),
            ("cancel_world_exit", "world-exit-cancel", ["doorToken": door, "leaseToken": "lease-1"]),
            ("apply_world_occurrence", "world-occurrence-request", ["target": "npc:Nemesis"]),
            ("cancel_world_occurrence", "world-occurrence-cancel", ["leaseToken": "world-occurrence-request"]),
        ]
        for (name, id, params) in actions {
            let action = SelectedWorkerCommand(rawValue: name)!
            XCTAssertTrue(!action.supportsOfflineIntent && action.requiresTrustedTarget(connected: false))
            var input = params
            input["requestId"] = "stale"
            let mutation = try Hades2CommandValidation.valueMutation(action, params: input, requestID: id)
            XCTAssertTrue(mutation.params as? [String: String] == params)
            XCTAssertTrue(mutation.requestID == id)
            input["requestId"] = id
            XCTAssertTrue(mutation.wireParams as? [String: String] == input)
        }
        for retired in [
            "set_next_room_reward_desired", "set_next_room_reward_once",
            "set_next_occurrence_desired", "set_next_occurrence_once",
        ] {
            XCTAssertTrue(SelectedWorkerCommand(rawValue: retired) == nil)
        }
    }
}
