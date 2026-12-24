import CoreFoundation
import Foundation

/// What a room command's status shows once the command has run. The worker
/// that sent it checks its reply here, and a later worker checks the receipt a
/// lost one left. The later one may never accept less than the first would.
enum HadesRoomEffect {
    typealias World = [String: Any]

    /// The commands a later worker can check as strictly as the one that sent
    /// them. The others are checked against the choice the player made or the
    /// doors before it. The journal keeps neither, so a lost one stays unknown.
    static let provable: Set<SelectedWorkerCommand> = [
        .spawnReward, .generateFishing, .generateChaosGate, .cancelWorldOccurrence,
    ]

    static let objects: Set<String> = ["trove", "well", "purge"]
    static let existingObject = "hades.error.chamberObjectExists"

    /// The room the Hero is in during a run.
    static func room(_ state: HadesColdConnect.Observation) -> (id: String, world: World)? {
        guard state.scene == "run", let world = state.fields["world"] as? World,
              let id = world["roomId"] as? String, !id.isEmpty else { return nil }
        return (id, world)
    }

    /// The House or Courtyard. A hub retains the ended run but no room.
    static func hub(_ state: HadesColdConnect.Observation) -> Bool {
        ["house", "courtyard"].contains(state.scene) && state.fields["world"] == nil
    }

    /// Why each facility cannot be placed. Every facility appears exactly
    /// once, as a choice or a refusal.
    static func objectReasons(_ world: World) -> [String: String]? {
        let reasons = [existingObject, "hades.error.chamberObjectPlacement", "hades.error.chamberObjectData"]
        guard let offered = world["objects"] as? [String],
              let blocked = world["objectReasons"] as? [String: String],
              offered.count + blocked.count == objects.count,
              Set(offered).union(blocked.keys) == objects,
              blocked.values.allSatisfy(reasons.contains) else { return nil }
        return blocked
    }

    static func canGenerate(_ action: SelectedWorkerCommand, _ world: World) -> (allowed: Bool, reason: String?)? {
        let (flag, reason) = action == .generateFishing ? ("canFish", "fishingReason") : ("canChaos", "chaosReason")
        guard let value = world[flag] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID(),
              world[reason] == nil || world[reason] is String else { return nil }
        return (value.boolValue, world[reason] as? String)
    }

    /// A blocked placement or changed progression can also disable Generate.
    /// Only the resident's existing point or gate confirms it.
    static func generated(_ action: SelectedWorkerCommand, _ world: World) -> Bool {
        guard let state = canGenerate(action, world) else { return false }
        return !state.allowed && state.reason == "existing"
    }

    /// The target of the occurrence this request reserved.
    static func occurrence(_ world: World, requestID: String) -> String? {
        guard let lease = world["occurrence"] as? World, let target = lease["target"] as? String, !target.isEmpty,
              let token = lease["leaseToken"] as? String,
              token.utf8.elementsEqual("occurrence:\(requestID)".utf8) else { return nil }
        return target
    }
}

extension HadesColdConnect {
    /// The record to journal for a lost worker's room command, or nil when its
    /// receipt does not show the command's effect. The row does not say which
    /// Hero or room the worker sent, so those cannot be compared. The resident
    /// checked them in the same call, before it changed anything.
    static func provenRetainedReceipt(_ bytes: Data, method: String, requestID: String, pid: Int32) -> [String: Any]? {
        guard let action = SelectedWorkerCommand(rawValue: method), HadesRoomEffect.provable.contains(action),
              let state = try? Observation(bytes, id: requestID, read: .command(method), pid: pid),
              state.ready else { return nil }
        let shown: Bool
        if let world = HadesRoomEffect.room(state)?.world {
            switch action {
            case .spawnReward: shown = true
            case .generateFishing, .generateChaosGate: shown = HadesRoomEffect.generated(action, world)
            case .cancelWorldOccurrence: shown = world["occurrence"] == nil
            default: shown = false
            }
        } else {
            shown = action == .spawnReward && HadesRoomEffect.hub(state)
        }
        guard shown else { return nil }
        return ["method": method, "requestId": requestID, "connected": true, "heroId": state.heroID]
    }

    /// Run actions belong to the room where the player made the choice.
    /// Only a hub reward can follow the Hero without a run-room token.
    func roomChoice(
        _ action: SelectedWorkerCommand, params: [String: Any], requestID: String,
        catalog: HadesCatalog,
        nextReceiptKey: MailboxRetainedKey? = nil,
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
        let nextReceiptKey = HadesRoomEffect.provable.contains(action) ? nextReceiptKey : nil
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
            guard let room, let active = HadesRoomEffect.room(state), active.id.utf8.elementsEqual(room.utf8) else { return nil }
            return active.world
        }
        if let room { values["roomId"] = room }
        if action == .spawnReward {
            // A hub retains the ended run. Its pickups are Hero-owned and
            // must not use the old room token, eligibility or multiplier.
            func ownsReward(_ state: Observation) -> Bool {
                if !roomless { return ownedWorld(state) != nil }
                // perform verifies the same Hero and lifetime. Walking between
                // the House and Courtyard does not change this ownership.
                return HadesRoomEffect.hub(state)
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
            guard let kind = params["object"] as? String, HadesRoomEffect.objects.contains(kind) else {
                throw WorkerFailure("invalid_value", "hades.error.invalidValue")
            }
            guard let blocked = HadesRoomEffect.objectReasons(world) else {
                throw WorkerFailure("runtime_not_ready", "hades.error.worldUnavailable")
            }
            if let reason = blocked[kind] { throw WorkerFailure("runtime_not_ready", reason) }
            values["object"] = kind
            // The last pedestal can remove several choices. Only 'exists'
            // on the requested one confirms its placement.
            matches = { HadesRoomEffect.objectReasons($0)?[kind] == HadesRoomEffect.existingObject }
        case .generateFishing, .generateChaosGate:
            guard let state = HadesRoomEffect.canGenerate(action, world), state.allowed, state.reason == nil else {
                throw WorkerFailure("runtime_not_ready", "hades.error.worldUnavailable")
            }
            matches = { HadesRoomEffect.generated(action, $0) }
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
            matches = { HadesRoomEffect.occurrence($0, requestID: id) == choice }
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

        // A lost or mismatched readback must not be retried.
        return try perform(action.rawValue, requestID: id, nextReceiptKey: nextReceiptKey,
                           deadline: deadline, current: current, validate: { row in
            guard let result = ownedWorld(row) else { return false }
            return matches(result)
        }, dispatch: { try dispatch($0, values) })
    }
}
