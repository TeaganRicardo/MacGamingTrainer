import Foundation
import Observation
import TrainerCore

@MainActor
@Observable
final class DeadCellsRunSelection {
    var selectedLiveExitID: String?
    var selectedMutationToAdd: String?
    var selectedMutationToRemove: String?

    func reconcile(_ observation: DeadCellsLiveObservation, changedRun: Bool,
                   changedScene: Bool, detached: Bool) {
        if changedRun || changedScene || !observation.exits.contains(where: { $0.id == selectedLiveExitID }) {
            selectedLiveExitID = nil
        }
        if detached || changedRun || observation.phase != .ready {
            selectedMutationToAdd = nil
            selectedMutationToRemove = nil
        } else {
            // The page may be hidden when a choice disappears.
            if let id = selectedMutationToRemove, observation.activeMutations?.contains(where: { $0.id == id }) != true {
                selectedMutationToRemove = nil
            }
            if let id = selectedMutationToAdd, !observation.availableMutations.contains(where: { $0.id == id }) {
                selectedMutationToAdd = nil
            }
        }
    }

    func clear() {
        selectedLiveExitID = nil
        selectedMutationToAdd = nil
        selectedMutationToRemove = nil
    }
}

extension DeadCellsModel {
    var liveExits: [DeadCellsLiveExit] { liveReady ? live?.exits ?? [] : [] }
    var effectiveLiveExit: DeadCellsLiveExit? {
        let exits = liveExits
        return exits.first { $0.id == runSelection.selectedLiveExitID } ?? exits.first
    }
    func performLiveEncounter(_ action: String, exitID: String? = nil, completion: ((Bool) -> Void)? = nil) {
        guard liveReady, unavailableReason(.liveEncounter) == nil,
              let runID = live?.runId, let sceneID = live?.encounter?.sceneId else { return }
        if action == "exit" {
            guard let exitID, liveExits.contains(where: { $0.id == exitID }) else { return }
        }
        let title = switch action {
        case "exit": DeadCellsCheats.teleportToExit.label.rawKey
        case "teleporters": DeadCellsCheats.activateTeleporters.label.rawKey
        default: DeadCellsCheats.revealMap.label.rawKey
        }
        send(.liveEncounter(action: action, runID: runID, sceneID: sceneID, exitID: exitID), operation: title, completion: completion)
    }

    func runActionUnavailableReason(_ id: String) -> TrainerTextToken? {
        switch id {
        case "refillFlasks":
            guard liveValue("healings") != nil else { return liveValueUnavailableReason }
            return unavailableReason(.liveRefillFlasks)
        case "addScroll":
            guard liveReady else { return liveValueUnavailableReason }
            return unavailableReason(.liveAddScroll)
        case "liftCurse": return liveValueUnavailableReason("curseCounter")
        case "clearMalaise": return liveValueUnavailableReason("heroInfection")
        case "freezeTimer": return freezeTimerUnavailableReason
        case "refreshShop", "restockShop":
            guard liveReady, live?.encounter != nil else { return liveValueUnavailableReason }
            return unavailableReason(id == "refreshShop" ? .liveRefreshShop : .liveRestockShop)
        case "revealMap", "activateTeleporters", "teleportToExit":
            guard liveReady, live?.encounter != nil else { return liveValueUnavailableReason }
            if let issue = unavailableReason(.liveEncounter) { return issue }
            if id == "teleportToExit", effectiveLiveExit == nil {
                return .init(key: "deadcells.status.noExitAvailable")
            }
            return nil
        default: return .init(key: "deadcells.live.actionUnavailable")
        }
    }

    func canPerformRunAction(_ id: String) -> Bool { runActionUnavailableReason(id) == nil }

    func performRunShortcut(_ id: String, completion: ((Bool) -> Void)? = nil) {
        guard canPerformRunAction(id) else { return }
        switch id {
        case "refillFlasks":
            guard let runID = live?.runId else { return }
            send(.liveRefillFlasks(runID: runID), operation: DeadCellsCheats.refillFlasks.label.rawKey, completion: completion)
        case "addScroll":
            guard let runID = live?.runId else { return }
            send(.liveAddScroll(runID: runID), operation: DeadCellsCheats.addScroll.label.rawKey, completion: completion)
        case "liftCurse": setLive("curseCounter", value: 0, operation: DeadCellsCheats.liftCurse.label.rawKey, completion: completion)
        case "clearMalaise": setLive("heroInfection", value: 0, operation: DeadCellsCheats.clearMalaise.label.rawKey, completion: completion)
        case "freezeTimer": toggleLiveFeature("freezeTimer", completion: completion)
        case "revealMap": performLiveEncounter("reveal", completion: completion)
        case "activateTeleporters": performLiveEncounter("teleporters", completion: completion)
        case "refreshShop":
            guard let runID = live?.runId, let sceneID = live?.encounter?.sceneId else { return }
            send(.liveRefreshShop(runID: runID, sceneID: sceneID), operation: DeadCellsCheats.refreshShop.label.rawKey, completion: completion)
        case "restockShop":
            guard let runID = live?.runId, let sceneID = live?.encounter?.sceneId else { return }
            send(.liveRestockShop(runID: runID, sceneID: sceneID), operation: DeadCellsCheats.restockShop.label.rawKey, completion: completion)
        case "teleportToExit": performLiveEncounter("exit", exitID: effectiveLiveExit?.id, completion: completion)
        default: break
        }
    }
}
