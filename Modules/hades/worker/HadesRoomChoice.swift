import Foundation

extension HadesColdConnect {
    /// A pending encounter belongs to the run, but each Apply or Cancel belongs
    /// to the room where the player made that choice. Never retarget stale input.
    func roomChoice(
        _ action: SelectedWorkerCommand, params: [String: Any], requestID: String,
        deadline: ContinuousClock.Instant, current: () -> ProcessLifetime?,
        dispatch: (String, [String: Any]) throws -> Receipt
    ) throws -> Observation {
        guard ready, let prior = observed else { throw WorkerFailure("not_connected", "hades.error.notConnected") }
        guard let target = params["target"] as? [String: Any],
              let hero = target["heroId"] as? String, !hero.isEmpty else {
            throw WorkerFailure("stale_target", "hades.error.staleTarget")
        }
        guard let room = params["roomId"] as? String, !room.isEmpty else {
            throw WorkerFailure("stale_room", "hades.error.staleRoom")
        }
        guard let id = WorkerRouter.validID(requestID) else {
            throw WorkerFailure("invalid_value", "hades.error.invalidValue")
        }
        guard hero.utf8.elementsEqual(prior.heroID.utf8) else {
            throw WorkerFailure("runtime_not_ready", "hades.error.staleTarget")
        }
        guard prior.scene == "run", let world = prior.fields["world"] as? [String: Any],
              let active = world["roomId"] as? String, active.utf8.elementsEqual(room.utf8) else {
            throw WorkerFailure("runtime_not_ready", "hades.error.staleRoom")
        }
        var values: [String: Any] = ["roomId": room, "target": ["heroId": hero], "requestId": id]
        let matches: ([String: Any]) -> Bool
        switch action {
        case .applyWorldOccurrence:
            guard let choice = params["targetID"] as? String,
                  let targets = world["occurrenceTargets"] as? [[String: Any]],
                  targets.contains(where: { $0["id"] as? String == choice }), !choice.isEmpty else {
                throw WorkerFailure("invalid_value", "hades.error.invalidValue")
            }
            guard world["occurrence"] == nil else {
                throw WorkerFailure("runtime_not_ready", "hades.error.worldUnavailable")
            }
            values["targetID"] = choice
            matches = { result in
                guard let lease = result["occurrence"] as? [String: Any], lease["target"] as? String == choice,
                      let token = lease["leaseToken"] as? String else { return false }
                return token.utf8.elementsEqual("occurrence:\(id)".utf8)
            }
        case .cancelWorldOccurrence:
            guard let token = params["leaseToken"] as? String, (1...384).contains(token.unicodeScalars.count) else {
                throw WorkerFailure("stale_target", "hades.error.staleTarget")
            }
            guard let lease = world["occurrence"] as? [String: Any],
                  let owned = lease["leaseToken"] as? String, owned.utf8.elementsEqual(token.utf8) else {
                throw WorkerFailure("runtime_not_ready", "hades.error.staleTarget")
            }
            values["leaseToken"] = token
            matches = { $0["occurrence"] == nil }
        case .applyWorldExit, .cancelWorldExit:
            let exit = try HadesExitChoice(action: action, params: params, world: world, requestID: id)
            values.merge(exit.values) { existing, _ in existing }
            matches = exit.matches
        default: throw WorkerFailure.invalid("Expected a room choice")
        }

        // Match the Host request in the observed lease, not the independent
        // dispatch nonce. A lost or mismatched readback must not be retried.
        return try perform(action.rawValue, requestID: id, deadline: deadline, current: current, validate: { row in
            guard row.scene == "run", let result = row.fields["world"] as? [String: Any],
                  let owner = result["roomId"] as? String, owner.utf8.elementsEqual(room.utf8) else { return false }
            return matches(result)
        }, dispatch: { try dispatch($0, values) })
    }
}
