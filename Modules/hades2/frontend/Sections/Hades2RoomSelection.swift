import Foundation
import Observation
import TrainerCore

@MainActor
@Observable
final class Hades2RoomSelection {
    private(set) var gardenScopeToken: String?
    var occurrenceTargets: [Hades2OccurrenceTarget] = []
    private(set) var worldActionExits: [Hades2WorldExit] = []
    private(set) var worldOccurrence: Hades2WorldOccurrenceLease?
    var selectedWorldExitToken = ""
    var selectedWorldExitTarget = ""
    private(set) var chaosGateProbability: Double?
    private(set) var gatheringProbabilities: [Hades2GatheringFamily: Double] = [:]
    private(set) var gatheringTargets: [Hades2GatheringFamily: Hades2GatheringTarget] = [:]
    private(set) var chaosGateTarget: Hades2GatheringTarget?
    private(set) var facilityOptions: [Hades2ChamberFacility] = []
    private(set) var facilityReason: String?
    var selectedFacilityID = ""
    var selectedNextOccurrenceTarget = ""

    var activeWorldOccurrenceTarget: String? { worldOccurrence?.target }
    var selectedWorldExit: Hades2WorldExit? {
        worldActionExits.first { $0.doorToken == selectedWorldExitToken }
    }
    var selectedWorldExitLease: Hades2WorldActionLease? { selectedWorldExit?.activeLease }
    /// The Target menu's current room type + reward choice.
    var selectedWorldExitChoice: Hades2WorldExitChoice? { Hades2WorldExitChoice(id: selectedWorldExitTarget) }
    var selectedFacility: Hades2ChamberFacility? {
        facilityOptions.first { $0.id == selectedFacilityID }
    }

    func repairWorldActionSelection(retainDraft: Bool = false) {
        if !worldActionExits.contains(where: { $0.doorToken == selectedWorldExitToken }) {
            selectedWorldExitToken = worldActionExits.first?.doorToken ?? ""
        }
        guard let exit = selectedWorldExit else {
            selectedWorldExitTarget = ""
            return
        }
        let draftAvailable = selectedWorldExitChoice.map(exit.isEnabled) ?? false
        if let lease = exit.activeLease, !retainDraft || !draftAvailable {
            selectedWorldExitTarget = lease.choice.id
            return
        }
        if !draftAvailable {
            selectedWorldExitTarget = exit.defaultChoice?.id ?? ""
        }
    }

    private func repairOccurrenceSelection() {
        if let active = activeWorldOccurrenceTarget {
            selectedNextOccurrenceTarget = active
        } else if !occurrenceTargets.contains(where: { $0.id == selectedNextOccurrenceTarget }) {
            selectedNextOccurrenceTarget = occurrenceTargets.first?.id ?? ""
        }
    }

    func applyDesired(_ patch: Hades2StatePatch) {
        if patch.chaosGateProbability.isPresent { chaosGateProbability = patch.chaosGateProbability.value }
        if patch.gatheringProbabilities.isPresent { gatheringProbabilities = patch.gatheringProbabilities.value ?? [:] }
    }

    func applyObservation(_ patch: Hades2StatePatch) {
        if let value = patch.occurrenceTargets {
            occurrenceTargets = value
            repairOccurrenceSelection()
        }
        if patch.worldActions.isPresent {
            let previousExit = selectedWorldExit
            worldActionExits = patch.worldActions.value?.exits ?? []
            worldOccurrence = patch.worldActions.value?.occurrence
            repairWorldActionSelection(retainDraft: previousExit?.doorToken == selectedWorldExit?.doorToken
                && previousExit?.activeLease == selectedWorldExitLease)
            repairOccurrenceSelection()
        }
        if patch.gatheringTargets.isPresent { gatheringTargets = patch.gatheringTargets.value ?? [:] }
        if patch.chaosGateTarget.isPresent { chaosGateTarget = patch.chaosGateTarget.value }
        if patch.facilityOptions.isPresent {
            facilityOptions = patch.facilityOptions.value ?? []
            if !facilityOptions.contains(where: { $0.id == selectedFacilityID }) {
                selectedFacilityID = facilityOptions.first(where: { $0.scopeToken != nil })?.id ?? facilityOptions.first?.id ?? ""
            }
        }
        if patch.facilityReason.isPresent {
            facilityReason = patch.facilityReason.value
        }
        if patch.gardenScopeToken.isPresent { gardenScopeToken = patch.gardenScopeToken.value }
    }

    func retireTargets() {
        gatheringTargets = [:]
        chaosGateTarget = nil
        facilityOptions = []
        facilityReason = nil
        selectedFacilityID = ""
        gardenScopeToken = nil
        worldActionExits = []
        worldOccurrence = nil
        selectedWorldExitToken = ""
        selectedWorldExitTarget = ""
        occurrenceTargets = []
        selectedNextOccurrenceTarget = ""
    }
}

extension Hades2TrainerModel {
    private var worldActionsSupported: Bool {
        connected && capabilities["worldActions"] == true && !exiting && protocolCompatible
    }
    var canApplyWorldAction: Bool {
        worldActionsSupported && permitsSceneAction(.admission, observing: .world)
    }
    var canApplyWorldExit: Bool {
        canApplyWorldAction && rooms.selectedWorldExit != nil
    }
    var selectedWorldExitWillUndo: Bool {
        guard let lease = rooms.selectedWorldExitLease else { return false }
        return rooms.selectedWorldExitChoice == lease.choice
    }
    var canSelectWorldExitTarget: Bool {
        guard canSelectWorldExit, let exit = rooms.selectedWorldExit else { return false }
        return exit.defaultChoice != nil
    }
    var canSelectWorldExit: Bool {
        worldActionsSupported && !waitingForForegroundScene(.world) && !rooms.worldActionExits.isEmpty
    }
    var canSelectWorldOccurrence: Bool {
        worldActionsSupported && !waitingForForegroundScene(.world)
            && (!rooms.occurrenceTargets.isEmpty || rooms.activeWorldOccurrenceTarget != nil)
    }
    var canSelectWorldOccurrenceTarget: Bool {
        worldActionsSupported && !waitingForForegroundScene(.world)
            && rooms.activeWorldOccurrenceTarget == nil && !rooms.occurrenceTargets.isEmpty
    }
    var selectedWorldExitActionUnavailable: TrainerTextToken? { selectedWorldExitActionUnavailable(for: .admission) }
    func selectedWorldExitActionUnavailable(for use: Availability) -> TrainerTextToken? {
        guard worldActionsSupported else { return presentation("hades2.error.worldActionUnavailable") }
        guard let exit = rooms.selectedWorldExit else { return presentation("hades2.worldActions.noExit") }
        guard permitsSceneAction(use, observing: .world) else { return presentation("hades2.workbench.unavailable") }
        if selectedWorldExitWillUndo || rooms.selectedWorldExitChoice.map(exit.isEnabled) == true { return nil }
        return presentation("hades2.worldActions.noTarget")
    }
    var selectedWorldExitActionAvailable: Bool { selectedWorldExitActionUnavailable == nil }

    var occurrenceActionUnavailable: TrainerTextToken? { occurrenceActionUnavailable(for: .admission) }
    func occurrenceActionUnavailable(for use: Availability) -> TrainerTextToken? {
        guard worldActionsSupported else { return presentation("hades2.error.worldActionUnavailable") }
        guard permitsSceneAction(use, observing: .world) else { return presentation("hades2.workbench.unavailable") }
        if rooms.activeWorldOccurrenceTarget != nil || rooms.occurrenceTargets.contains(where: { $0.id == rooms.selectedNextOccurrenceTarget }) {
            return nil
        }
        return presentation("hades2.worldActions.noTarget")
    }
    var occurrenceActionAvailable: Bool { occurrenceActionUnavailable == nil }
    private func validOccurrenceProbability(_ value: Double?) -> Bool {
        guard let value else { return true }
        return value.isFinite && (0...100).contains(value)
    }

    func setGatheringProbability(_ family: Hades2GatheringFamily, probability: Double?) {
        guard canEditDesired, validOccurrenceProbability(probability),
              rooms.gatheringProbabilities[family] != probability else { return }
        sendEdit(request: .setGathering(family: family, probability: probability), title: "hades2.gathering.apply")
    }

    func setChaosGateProbability(_ probability: Double?) {
        guard canEditDesired, validOccurrenceProbability(probability),
              rooms.chaosGateProbability != probability else { return }
        sendEdit(request: .setChaosGate(probability: probability), title: "hades2.chaosGate.apply")
    }

    func canGenerateGathering(_ family: Hades2GatheringFamily, for use: Availability = .admission) -> Bool {
        connected && permitsSceneAction(use, observing: .gathering) && !exiting && protocolCompatible
            && rooms.gatheringTargets[family]?.available == true
    }

    var canSelectFacility: Bool {
        connected && !waitingForForegroundScene(.facility) && !rooms.facilityOptions.isEmpty
    }

    var canGenerateFacility: Bool { canGenerateFacility(for: .admission) }
    func canGenerateFacility(for use: Availability) -> Bool {
        connected && permitsSceneAction(use, observing: .facility) && !exiting && protocolCompatible
            && rooms.selectedFacility?.scopeToken != nil
    }

    @discardableResult
    func generateChamberFacility(completion: ((Bool) -> Void)? = nil) -> Bool {
        guard canGenerateFacility, let facility = rooms.selectedFacility, let token = facility.scopeToken else { return false }
        send(.generateChamberFacility(facility: facility.id, scopeToken: token),
             title: "hades2.facility.title", announceSuccess: false, completion: completion)
        return true
    }

    var canGenerateChaosGate: Bool { canGenerateChaosGate(for: .admission) }
    func canGenerateChaosGate(for use: Availability) -> Bool {
        connected && permitsSceneAction(use, observing: .chaosGate) && !exiting && protocolCompatible
            && rooms.chaosGateTarget?.available == true
    }

    @discardableResult
    func generateChaosGate(completion: ((Bool) -> Void)? = nil) -> Bool {
        guard canGenerateChaosGate, let token = rooms.chaosGateTarget?.scopeToken else { return false }
        send(.generateChaosGate(scopeToken: token),
             title: "hades2.shortcut.generateChaosGate",
             announceSuccess: false, completion: completion)
        return true
    }

    var canMatureGarden: Bool { canMatureGarden(for: .admission) }
    func canMatureGarden(for use: Availability) -> Bool {
        connected && permitsSceneAction(use, observing: .garden) && !exiting && protocolCompatible
            && capabilities["matureGarden"] == true && rooms.gardenScopeToken != nil
    }

    @discardableResult
    func matureGarden(completion: ((Bool) -> Void)? = nil) -> Bool {
        guard canMatureGarden, let token = rooms.gardenScopeToken else { return false }
        send(.matureGarden(scopeToken: token), title: "hades2.garden.title",
             announceSuccess: false, completion: completion)
        return true
    }

    @discardableResult
    func generateGathering(
        _ family: Hades2GatheringFamily,
        completion: ((Bool) -> Void)? = nil
    ) -> Bool {
        guard canGenerateGathering(family), let token = rooms.gatheringTargets[family]?.scopeToken else { return false }
        send(
            .generateGathering(family: family, scopeToken: token),
            title: family.shortcutAction.presentationKey,
            announceSuccess: false,
            completion: completion
        )
        return true
    }

    @discardableResult
    func toggleSelectedWorldExit(completion: ((Bool) -> Void)? = nil) -> Bool {
        guard canApplyWorldExit, let exit = rooms.selectedWorldExit else { return false }
        if let lease = exit.activeLease, selectedWorldExitWillUndo {
            send(
                .cancelWorldExit(doorToken: exit.doorToken, leaseToken: lease.leaseToken),
                title: "hades2.worldActions.modifyExit",
                completion: completion
            )
            return true
        }
        guard let choice = rooms.selectedWorldExitChoice, exit.isEnabled(choice) else { return false }
        // One-shot: a lost reply is an unknown outcome and is never resent.
        send(
            .applyWorldExit(doorToken: exit.doorToken, room: choice.room, reward: choice.reward),
            title: "hades2.worldActions.modifyExit",
            completion: { [weak self] success in
                if !success, let self, self.rooms.selectedWorldExitToken == exit.doorToken,
                   self.rooms.selectedWorldExitChoice == choice, let lease = self.rooms.selectedWorldExitLease {
                    self.rooms.selectedWorldExitTarget = lease.choice.id
                }
                completion?(success)
            }
        )
        return true
    }

    @discardableResult
    func toggleNextOccurrence(completion: ((Bool) -> Void)? = nil) -> Bool {
        guard canApplyWorldAction else { return false }
        if let active = rooms.worldOccurrence {
            send(
                .cancelWorldOccurrence(leaseToken: active.leaseToken),
                title: "hades2.worldActions.specifyOccurrence",
                completion: completion
            )
            return true
        }
        guard !rooms.selectedNextOccurrenceTarget.isEmpty,
              rooms.occurrenceTargets.contains(where: { $0.id == rooms.selectedNextOccurrenceTarget }) else {
            return false
        }
        send(
            .applyWorldOccurrence(target: rooms.selectedNextOccurrenceTarget),
            title: "hades2.worldActions.specifyOccurrence",
            completion: completion
        )
        return true
    }
}
