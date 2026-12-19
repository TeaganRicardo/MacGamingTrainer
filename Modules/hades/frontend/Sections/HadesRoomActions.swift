import Foundation
import Observation
import TrainerCore

@MainActor
@Observable
final class HadesRoomActions {
    private(set) var world: HadesWorldObservation?
    var selectedWorldExitToken = ""
    var selectedWorldExitTarget = ""
    var selectedWorldOccurrenceTarget = ""
    var selectedChamberObject = "trove"
    private(set) var worldRewards: [HadesWorldReward] = []
    /// The shown selection of each Generate row; its shortcut generates it.
    var selectedRewards: [HadesRewardGroup: String] = [:]

    private(set) var fishingChance: Double?
    private(set) var chaosGateChance: Double?
    // A refused edit may leave the chance itself unchanged. Only the row
    // that sent the request needs to reconcile its completed draft.
    fileprivate(set) var fishingChanceRevision: UInt64 = 0
    fileprivate(set) var chaosGateChanceRevision: UInt64 = 0

    fileprivate struct PendingOccurrenceEdit {
        let id: UUID
        let action: HadesShortcutAction
        let owner: HadesTrainerModel.OccurrenceActionOwner
        var followup: ((Bool) -> Void)?
    }
    fileprivate var pendingOccurrenceEdit: PendingOccurrenceEdit?
    var pairedOccurrence: HadesShortcutAction? { pendingOccurrenceEdit?.action }

    var selectedWorldExit: HadesWorldDoor? {
        world?.doors.first { $0.effectiveDoorToken == selectedWorldExitToken }
    }
    var selectedWorldExitLease: HadesWorldActionLease? { selectedWorldExit?.activeLease }
    var selectedWorldExitTargetLocked: Bool { selectedWorldExitLease != nil }
    var selectedWorldExitChoice: HadesWorldExitChoice? { HadesWorldExitChoice(id: selectedWorldExitTarget) }

    var hasApplicableExit: Bool {
        guard let exit = selectedWorldExit else { return false }
        if exit.activeLease != nil { return true }
        return selectedWorldExitChoice.map(exit.isEnabled) ?? false
    }
    var worldOccurrenceTargets: [HadesWorldOccurrenceTarget] {
        world?.worldOccurrenceTargets ?? []
    }
    var worldOccurrenceLease: HadesWorldOccurrenceLease? { world?.occurrence }

    var hasApplicableOccurrence: Bool {
        if worldOccurrenceLease != nil { return true }
        return worldOccurrenceTargets.contains { $0.id == selectedWorldOccurrenceTarget }
    }

    /// One Generate row's rewards, in world-catalog order.
    func rewards(in group: HadesRewardGroup) -> [HadesWorldReward] { worldRewards.filter { $0.group == group } }

    func applyCatalog(_ decoded: HadesCatalogPayload) {
        worldRewards = decoded.worldRewards ?? []
        // Each Generate row shows a reward the catalog still offers it.
        for group in HadesRewardGroup.allCases {
            let offered = rewards(in: group)
            if !offered.contains(where: { $0.id == selectedRewards[group] }) {
                selectedRewards[group] = offered.first?.id
            }
        }
    }

    func applyChances(_ state: HadesObservation, fields: Dictionary<String, Any>.Keys) {
        if fields.contains("fishingChance") { fishingChance = state.fishingChance }
        if fields.contains("chaosGateChance") { chaosGateChance = state.chaosGateChance }
    }

    func apply(_ observation: HadesWorldObservation?) {
        world = observation
        repairWorldActionSelection()
    }

    func withdraw() {
        world = nil
    }

    func reset() {
        world = nil
        selectedWorldExitToken = ""
        selectedWorldExitTarget = ""
        selectedWorldOccurrenceTarget = ""
        selectedChamberObject = "trove"
    }

    func cancelPendingEdit() {
        pendingOccurrenceEdit = nil
    }

    func repairWorldActionSelection() {
        let doors = world?.doors ?? []
        if !doors.contains(where: { $0.effectiveDoorToken == selectedWorldExitToken }) {
            selectedWorldExitToken = doors.first?.effectiveDoorToken ?? ""
        }
        if let exit = selectedWorldExit {
            if let lease = exit.activeLease {
                selectedWorldExitTarget = lease.choice.id
            } else if !(selectedWorldExitChoice.map(exit.isEnabled) ?? false) {
                selectedWorldExitTarget = exit.defaultChoice?.id ?? ""
            }
        } else {
            selectedWorldExitTarget = ""
        }

        if let occurrence = worldOccurrenceLease {
            selectedWorldOccurrenceTarget = occurrence.target
        } else if !worldOccurrenceTargets.contains(where: { $0.id == selectedWorldOccurrenceTarget }) {
            selectedWorldOccurrenceTarget = worldOccurrenceTargets.first?.id ?? ""
        }

        if world?.chamberObjectChoices.contains(selectedChamberObject) != true {
            selectedChamberObject = world?.objects.first ?? world?.chamberObjectChoices.first ?? "trove"
        }
    }
}

extension HadesTrainerModel {
    struct OccurrenceActionOwner: Equatable {
        let launch: TrainerTargetObservation
        let hero: HadesHeroTarget
        let roomID: String
        let observationGeneration: UInt64
        let profileGeneration: UInt64
    }

    var canSelectWorldExit: Bool {
        canMutate && rooms.world?.doors.isEmpty == false
    }
    var canSelectWorldExitTarget: Bool {
        guard canSelectWorldExit, !rooms.selectedWorldExitTargetLocked,
              let exit = rooms.selectedWorldExit else { return false }
        return exit.defaultChoice != nil
    }
    var selectedWorldExitActionAvailable: Bool {
        canMutate && canAcceptRuntimeAction && rooms.hasApplicableExit
    }

    var canSelectWorldOccurrence: Bool {
        canMutate && (!rooms.worldOccurrenceTargets.isEmpty || rooms.worldOccurrenceLease != nil)
    }
    var worldOccurrenceActionAvailable: Bool {
        canMutate && canAcceptRuntimeAction && rooms.hasApplicableOccurrence
    }

    var canSelectChamberObject: Bool {
        canMutate && rooms.world?.chamberObjectChoices.isEmpty == false
    }
    var chamberObjectActionAvailable: Bool {
        guard canMutate && canAcceptRuntimeAction else { return false }
        return rooms.world?.objects.contains(rooms.selectedChamberObject) == true
    }

    func setFishingChance(_ chance: Double?, completion: ((Bool) -> Void)? = nil) {
        setOccurrenceChance(chance, for: .generateFishing, completion: completion)
    }

    func setChaosGateChance(_ chance: Double?, completion: ((Bool) -> Void)? = nil) {
        setOccurrenceChance(chance, for: .generateChaosGate, completion: completion)
    }

    var occurrenceActionOwner: OccurrenceActionOwner? {
        guard canMutate, let target, let roomID = rooms.world?.roomId else { return nil }
        return OccurrenceActionOwner(launch: currentLaunch, hero: target, roomID: roomID,
                                     observationGeneration: runtimeOwnerGeneration, profileGeneration: profileDraftGeneration)
    }

    private func canFollowOccurrenceEdit(_ action: HadesShortcutAction) -> Bool {
        guard !requiresTargetRestart, pendingBlockingRequests == 1,
              let edit = rooms.pendingOccurrenceEdit, edit.action == action, edit.followup == nil else { return false }
        return edit.owner == occurrenceActionOwner
    }

    func setOccurrenceChance(_ chance: Double?, for action: HadesShortcutAction,
                                     fromPairedAction: Bool = false, completion: ((Bool) -> Void)? = nil) {
        guard canEditIntent, chance.map({ $0.isFinite && (0...100).contains($0) }) ?? true else {
            completion?(false)
            return
        }
        let fishing = action == .generateFishing
        let current = fishing ? rooms.fishingChance : rooms.chaosGateChance
        guard pendingBlockingRequests > 0 || chance != current else {
            completion?(true)
            return
        }
        let id = UUID()
        // An explicit Generate may finish the field in its own button
        // action. Only that row may follow the acknowledged edit.
        if fromPairedAction, shortcutUnavailableReason(action) == nil, let owner = occurrenceActionOwner {
            rooms.pendingOccurrenceEdit = HadesRoomActions.PendingOccurrenceEdit(id: id, action: action, owner: owner)
        }
        send(fishing ? .setFishingChance(chance) : .setChaosGateChance(chance),
             operation: fishing ? "hades.fishing.probability" : "hades.chaosGate.probability") { [weak self] ok in
            if let self {
                if fishing { self.rooms.fishingChanceRevision &+= 1 }
                else { self.rooms.chaosGateChanceRevision &+= 1 }
                if let edit = self.rooms.pendingOccurrenceEdit, edit.id == id {
                    self.rooms.pendingOccurrenceEdit = nil
                    edit.followup?(ok && edit.owner == self.occurrenceActionOwner)
                }
            }
            completion?(ok)
        }
    }

    @discardableResult
    func worldAction(_ request: HadesRequest, roomID: String?, operation: String,
                     repeatableSpawn: Bool = false, completion: ((Bool) -> Void)? = nil) -> Bool {
        guard let roomID, roomID == rooms.world?.roomId else {
            presentFeedback(TrainerTextToken(key: "hades.error.staleRoom"), tone: .warning)
            return false
        }
        return sendToHero(request, extraParams: ["roomId": roomID], target: target,
                          operation: operation, repeatableSpawn: repeatableSpawn, completion: completion)
    }

    @discardableResult
    func toggleSelectedWorldExit(completion: ((Bool) -> Void)? = nil) -> Bool {
        guard canMutate && canAcceptRuntimeAction, let exit = rooms.selectedWorldExit else { return false }
        if let lease = exit.activeLease {
            return worldAction(
                .cancelWorldExit(doorToken: exit.effectiveDoorToken, leaseToken: lease.leaseToken),
                roomID: rooms.world?.roomId,
                operation: "hades.worldActions.modifyExit", completion: completion
            )
        }
        guard let choice = rooms.selectedWorldExitChoice, exit.isEnabled(choice) else {
            return false
        }
        return worldAction(
            .applyWorldExit(doorToken: exit.effectiveDoorToken, room: choice.room, reward: choice.reward),
            roomID: rooms.world?.roomId,
            operation: "hades.worldActions.modifyExit", completion: completion
        )
    }

    @discardableResult
    func toggleWorldOccurrence(completion: ((Bool) -> Void)? = nil) -> Bool {
        guard canMutate && canAcceptRuntimeAction else { return false }
        if let lease = rooms.worldOccurrenceLease {
            return worldAction(
                .cancelWorldOccurrence(leaseToken: lease.leaseToken),
                roomID: rooms.world?.roomId,
                operation: "hades.occurrence.title", completion: completion
            )
        }
        guard rooms.worldOccurrenceTargets.contains(where: { $0.id == rooms.selectedWorldOccurrenceTarget }) else {
            return false
        }
        return worldAction(
            .applyWorldOccurrence(targetID: rooms.selectedWorldOccurrenceTarget),
            roomID: rooms.world?.roomId,
            operation: "hades.occurrence.title", completion: completion
        )
    }

    @discardableResult
    func generateSelectedChamberObject(completion: ((Bool) -> Void)? = nil) -> Bool {
        guard chamberObjectActionAvailable else { return false }
        return worldAction(
            .generateChamberObject(object: rooms.selectedChamberObject),
            roomID: rooms.world?.roomId,
            operation: "hades.chamberObject", completion: completion
        )
    }

    @discardableResult
    func generateFishing(completion: ((Bool) -> Void)? = nil) -> Bool {
        generateOccurrence(.generateFishing, completion: completion)
    }

    @discardableResult
    func generateChaosGate(completion: ((Bool) -> Void)? = nil) -> Bool {
        generateOccurrence(.generateChaosGate, completion: completion)
    }

    private func generateOccurrence(_ action: HadesShortcutAction, completion: ((Bool) -> Void)?) -> Bool {
        if canFollowOccurrenceEdit(action) {
            rooms.pendingOccurrenceEdit?.followup = { [weak self] success in
                guard success, self?.generateOccurrence(action, completion: completion) == true
                else { completion?(false); return }
            }
            return true
        }
        guard shortcutUnavailableReason(action) == nil else { return false }
        let fishing = action == .generateFishing
        return worldAction(fishing ? .generateFishing : .generateChaosGate, roomID: rooms.world?.roomId,
                           operation: fishing ? "hades.generateFishing" : "hades.generateChaosGate", completion: completion)
    }
    /// A Generate row acts for a ready Hero in an observed run room, the House or the Courtyard.
    var canSpawnReward: Bool {
        canMutate && canQueueAnotherSpawn && scenePolicy.allowsReward(hasWorld: rooms.world != nil)
    }

    /// Generates one reward of a row in the current room; false when the row cannot act on it.
    @discardableResult
    func spawnReward(_ reward: String, in group: HadesRewardGroup, completion: ((Bool) -> Void)? = nil) -> Bool {
        guard canSpawnReward, rooms.rewards(in: group).contains(where: { $0.id == reward }) else { return false }
        if rooms.world == nil {
            return sendToHero(
                .spawnReward(reward),
                target: target,
                operation: "hades.spawnReward",
                repeatableSpawn: true,
                warnIfRunOwned: true,
                warningKey: HadesScenePolicy.rewardReset,
                completion: completion
            )
        }
        return worldAction(.spawnReward(reward), roomID: rooms.world?.roomId,
                           operation: "hades.spawnReward", repeatableSpawn: true, completion: completion)
    }
}
