import TrainerCore

struct DeadCellsLiveEquipment: Decodable, Equatable {
    let slot: String
    let token: Int
    let itemId: String
    let title: String
    let names: [String: String]
    let level: Int
    let affixes: [DeadCellsLiveChoice]
    let inactiveAffixes: [DeadCellsLiveChoice]
}

struct DeadCellsLiveCompatibleAffixes: Decodable, Equatable {
    let slot: String
    let token: Int
    let choices: [DeadCellsLiveChoice]
}

extension DeadCellsModel {
    var liveMutationGeneration: Int? { liveReady ? live?.runId : nil }
    var liveMutations: [DeadCellsLiveChoice] { liveReady ? live?.activeMutations ?? [] : [] }
    var liveMutationChoices: [DeadCellsLiveChoice] { liveReady ? live?.mutationChoices ?? [] : [] }
    var canEditLiveMutations: Bool { liveReady && unavailableReason(.liveMutation) == nil }

    func performLiveMutation(_ action: String, id: String) {
        guard canEditLiveMutations, let runID = liveMutationGeneration else { return }
        let title = action == "remove" ? DeadCellsPlannedFunctions.removeMutation.titleKey
            : DeadCellsPlannedFunctions.acquireMutation.titleKey
        send(.liveMutation(action: action, runID: runID, id: id), operation: title)
    }

    var liveEquipmentGeneration: Int? { liveReady ? live?.runId : nil }
    var liveEquipment: [DeadCellsLiveEquipment] { liveReady ? live?.equipment ?? [] : [] }
    var canEditLiveEquipment: Bool { liveReady && unavailableReason(.liveAffix) == nil }

    func compatibleLiveAffixes(for item: DeadCellsLiveEquipment) -> [DeadCellsLiveChoice]? {
        guard liveEquipment.contains(item), let options = live?.compatibleAffixes,
              options.slot == item.slot, options.token == item.token else { return nil }
        return options.choices
    }

    func requestLiveAffixChoices(for item: DeadCellsLiveEquipment) {
        guard canEditLiveEquipment, liveEquipment.contains(item), let runID = liveEquipmentGeneration else { return }
        send(.liveAffix(action: "options", runID: runID, slot: item.slot, token: item.token, id: nil),
             operation: "deadcells.feature.equipment.loadModifiers", announceSuccess: false)
    }

    func performLiveAffix(_ action: String, id: String, item: DeadCellsLiveEquipment) {
        guard canEditLiveEquipment, liveEquipment.contains(item), let runID = liveEquipmentGeneration else { return }
        let operation = action == "remove" ? "deadcells.feature.equipment.removeModifier"
            : "deadcells.feature.equipment.addModifier"
        send(.liveAffix(action: action, runID: runID, slot: item.slot, token: item.token, id: id),
             operation: operation)
    }

    func setLiveGearLevel(_ level: Int, item: DeadCellsLiveEquipment) {
        guard (1...50).contains(level), level != item.level, liveReady, unavailableReason(.liveGearLevel) == nil,
              liveEquipment.contains(item), let runID = liveEquipmentGeneration else { return }
        send(.liveGearLevel(runID: runID, slot: item.slot, token: item.token, level: level),
             operation: DeadCellsPlannedFunctions.gearLevel.titleKey)
    }

    func workbenchUnavailableReason(_ function: DeadCellsPlannedFunction) -> TrainerTextToken? {
        switch function.id {
        case "freezeTimer", "refillFlasks", "liftCurse", "clearMalaise", "addScroll", "revealMap", "refreshShop",
             "teleportToExit":
            return runActionUnavailableReason(function.id)
        case "health": return liveValueUnavailableReason("life")
        case "cells": return liveValueUnavailableReason("cells")
        case "gold": return liveValueUnavailableReason("money")
        case "flasks": return liveValueUnavailableReason("healings")
        case "brutality": return liveValue("brutalityTier") == nil ? liveValueUnavailableReason : nil
        case "tactics": return liveValue("tacticTier") == nil ? liveValueUnavailableReason : nil
        case "survival": return liveValue("survivalTier") == nil ? liveValueUnavailableReason : nil
        case "curse": return liveValueUnavailableReason("curseCounter")
        case "malaise": return liveValueUnavailableReason("heroInfection")
        case "levelTime": return liveValue("gameTimeS") == nil ? liveValueUnavailableReason : nil
        case "removeMutation", "acquireMutation":
            return canEditLiveMutations ? nil : liveValueUnavailableReason
        case "setModifier", "gearLevel":
            return canEditLiveEquipment ? nil : liveValueUnavailableReason
        case "invincibility", "unlimitedJumps", "noMalaise":
            return liveToggleUnavailableReason(function.id)
        default: return function.reason
        }
    }
}
