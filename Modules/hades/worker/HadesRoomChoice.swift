import CoreFoundation
import Foundation

extension HadesColdConnect {
    /// Run actions belong to the room where the player made the choice.
    /// Only a hub reward can follow the Hero without a run-room token.
    func roomChoice(
        _ action: SelectedWorkerCommand, params: [String: Any], requestID: String,
        catalog: HadesCatalog,
        nextReceiptKey: (() -> (generationHigh: UInt64, generationLow: UInt64, sequence: UInt64)?)? = nil,
        deadline: ContinuousClock.Instant, current: () -> ProcessLifetime?,
        dispatch: (String, [String: Any]) throws -> Receipt
    ) throws -> Observation {
        guard ready, let prior = observed else { throw WorkerFailure("not_connected", "hades.error.notConnected") }
        guard let target = params["target"] as? [String: Any],
              let hero = target["heroId"] as? String, !hero.isEmpty else {
            throw WorkerFailure("stale_target", "hades.error.staleTarget")
        }
        let room = params["roomId"] as? String
        let roomless = action == .spawnReward && (params["roomId"] == nil || params["roomId"] is NSNull)
        guard roomless || room?.isEmpty == false else {
            throw WorkerFailure("stale_room", "hades.error.staleRoom")
        }
        guard let id = WorkerRouter.validID(requestID) else {
            throw WorkerFailure("invalid_value", "hades.error.invalidValue")
        }
        var values: [String: Any] = ["target": ["heroId": hero], "requestId": id]
        if action == .spawnReward {
            guard let reward = params["reward"] as? String, catalog.rewardIDs.contains(Data(reward.utf8)) else {
                throw WorkerFailure("invalid_value", "hades.error.invalidValue")
            }
            values["reward"] = reward
        }
        guard hero.utf8.elementsEqual(prior.heroID.utf8) else {
            throw WorkerFailure("runtime_not_ready", "hades.error.staleTarget")
        }
        let stale = WorkerFailure("runtime_not_ready", "hades.error.staleRoom")
        func ownedWorld(_ state: Observation) -> [String: Any]? {
            guard let room, state.scene == "run", let world = state.fields["world"] as? [String: Any],
                  let active = world["roomId"] as? String, active.utf8.elementsEqual(room.utf8) else { return nil }
            return world
        }
        if let room { values["roomId"] = room }
        if action == .spawnReward {
            // A hub retains the ended run. Its pickups are Hero-owned and
            // must not use the old room token, eligibility or multiplier.
            func ownsReward(_ state: Observation) -> Bool {
                if !roomless { return ownedWorld(state) != nil }
                // perform verifies the same Hero and lifetime. Walking between
                // the House and Courtyard does not change this ownership.
                return ["house", "courtyard"].contains(state.scene) && state.fields["world"] == nil
            }
            // The resident returns status, not an ID for the spawned pickup.
            guard ownsReward(prior) else { throw stale }
            return try perform(action.rawValue, requestID: id, nextReceiptKey: nextReceiptKey,
                               deadline: deadline, current: current,
                               validate: ownsReward, dispatch: { try dispatch($0, values) })
        }
        guard let world = ownedWorld(prior) else { throw stale }
        let matches: ([String: Any]) -> Bool
        switch action {
        case .generateChamberObject:
            let kinds: Set<String> = ["trove", "well", "purge"]
            guard let kind = params["object"] as? String, kinds.contains(kind) else {
                throw WorkerFailure("invalid_value", "hades.error.invalidValue")
            }
            let existing = "hades.error.chamberObjectExists"
            let reasons = [existing, "hades.error.chamberObjectPlacement", "hades.error.chamberObjectData"]
            func unavailable(_ state: [String: Any]) -> [String: String]? {
                // Every facility appears exactly once, as a choice or a refusal.
                guard let offered = state["objects"] as? [String],
                      let blocked = state["objectReasons"] as? [String: String],
                      offered.count + blocked.count == kinds.count,
                      Set(offered).union(blocked.keys) == kinds,
                      blocked.values.allSatisfy(reasons.contains) else { return nil }
                return blocked
            }
            guard let blocked = unavailable(world) else {
                throw WorkerFailure("runtime_not_ready", "hades.error.worldUnavailable")
            }
            if let reason = blocked[kind] { throw WorkerFailure("runtime_not_ready", reason) }
            values["object"] = kind
            // The last pedestal can remove several choices. Only 'exists'
            // on the requested one confirms its placement.
            matches = { unavailable($0)?[kind] == existing }
        case .generateFishing, .generateChaosGate:
            let (flag, reason) = action == .generateFishing ? ("canFish", "fishingReason") : ("canChaos", "chaosReason")
            func available(_ state: [String: Any]) -> Bool? {
                guard let value = state[flag] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
                return value.boolValue
            }
            guard available(world) == true, world[reason] == nil else {
                throw WorkerFailure("runtime_not_ready", "hades.error.worldUnavailable")
            }
            // A blocked placement or changed progression can also disable
            // Generate. Only the resident's existing point/gate confirms it.
            matches = { available($0) == false && $0[reason] as? String == "existing" }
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

        // Keep the Host request distinct from the dispatch nonce. A lost
        // or mismatched readback must not be retried.
        return try perform(action.rawValue, requestID: id, nextReceiptKey: nextReceiptKey,
                           deadline: deadline, current: current, validate: { row in
            guard let result = ownedWorld(row) else { return false }
            return matches(result)
        }, dispatch: { try dispatch($0, values) })
    }
}
