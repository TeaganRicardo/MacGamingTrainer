import Foundation

@main
struct Hades2WorldCommandProtocol {
    typealias Fields = [String: Any]
    typealias Validator = (Fields) throws -> Fields

    static func main() throws {
        let cases: [(String, Fields, Validator)] = [
            ("apply_world_exit", ["doorToken": "fixture-door", "room": "combat", "reward": "WeaponUpgrade"],
                Hades2CommandValidation.validateWorldExitApply),
            ("cancel_world_exit", ["doorToken": "fixture-door", "leaseToken": "fixture-lease"],
                Hades2CommandValidation.validateWorldExitCancel),
            ("apply_world_occurrence", ["target": "npc:Nemesis"], Hades2CommandValidation.validateWorldOccurrenceApply),
            ("cancel_world_occurrence", ["leaseToken": "fixture-occurrence"],
                Hades2CommandValidation.validateWorldOccurrenceCancel),
        ]
        for (name, expected, validate) in cases {
            let command = Hades2Command(rawValue: name)!
            precondition(command.timeout == 6 && !command.supportsOfflineIntent && !command.requiresTargetOwnership, name)
            precondition(command.requiresTrustedTarget(connected: false) && command.requiresTrustedTarget(connected: true), name)
            var input = expected
            input["requestId"] = "not-a-validated-parameter"
            let actual = try validate(input)
            precondition(NSDictionary(dictionary: actual).isEqual(to: expected), "\(name): \(actual)")
        }

        let retired = ["set_next_room_reward_desired", "set_next_room_reward_once",
                       "set_next_occurrence_desired", "set_next_occurrence_once"]
        for name in retired {
            precondition(Hades2Command(rawValue: name) == nil, name)
        }
        print("Hades II world protocol: four validated payloads and admission rules, four retired command names")
    }
}
