import TrainerCore

enum DeadCellsEquipmentSlot: String, CaseIterable {
    case primary = "weapon1"
    case secondary = "weapon2"
    case leftSkill = "skill1"
    case rightSkill = "skill2"
    case amulet, backpack

    var titleKey: String {
        let key: String = switch self {
        case .primary: "primary"
        case .secondary: "secondary"
        case .leftSkill: "leftSkill"
        case .rightSkill: "rightSkill"
        case .amulet, .backpack: rawValue
        }
        return "deadcells.feature.slot." + key
    }
}

struct DeadCellsLiveEquipment: Decodable, Equatable {
    let slot: String
    let token: Int
    let itemId: String
    let title: String
    let names: [String: String]
    let level: Int
    let quality: Int
    let legendary: Bool
    let canMakeLegendary: Bool
    let affixes: [DeadCellsLiveChoice]
    let inactiveAffixes: [DeadCellsLiveChoice]
}

struct DeadCellsLiveCompatibleAffixes: Decodable, Equatable {
    let slot: String
    let token: Int
    let choices: [DeadCellsLiveChoice]
}

enum DeadCellsWardrobeKind: String, Decodable {
    case outfit, head

    var function: DeadCellsDestination {
        switch self {
        case .outfit: DeadCellsWorkbench.wearOutfit
        case .head: DeadCellsWorkbench.wearHead
        }
    }

    var command: DeadCellsCommand {
        switch self {
        case .outfit: .liveOutfit
        case .head: .liveHead
        }
    }
}

extension DeadCellsModel {
    var liveMutationGeneration: Int? { liveReady ? live?.runId : nil }
    var liveMutations: [DeadCellsLiveChoice] { liveReady ? live?.activeMutations ?? [] : [] }
    var liveMutationChoices: [DeadCellsLiveChoice] { liveReady ? live?.availableMutations ?? [] : [] }
    var mutationRemovalIssue: TrainerTextToken? {
        guard liveReady else { return liveValueUnavailableReason }
        if let issue = unavailableReason(.liveMutation) { return issue }
        return liveMutations.contains { $0.id == selectedMutationToRemove }
            ? nil : .init(key: "deadcells.status.selectMutation")
    }

    var mutationAdditionIssue: TrainerTextToken? {
        guard liveReady else { return liveValueUnavailableReason }
        if let issue = unavailableReason(.liveMutation) { return issue }
        guard liveMutationChoices.contains(where: { $0.id == selectedMutationToAdd }) else {
            return .init(key: "deadcells.status.selectMutation")
        }
        return nil
    }

    var mutationResetIssue: TrainerTextToken? {
        liveReady ? unavailableReason(.liveResetMutations) : liveValueUnavailableReason
    }

    func performLiveMutation(_ action: String, id: String) {
        guard let runID = liveMutationGeneration else { return }
        if action == "remove" {
            guard mutationRemovalIssue == nil, id == selectedMutationToRemove else { return }
        } else {
            guard action == "add", mutationAdditionIssue == nil, id == selectedMutationToAdd else { return }
        }
        let title = action == "remove" ? DeadCellsWorkbench.removeMutation.titleKey
            : DeadCellsWorkbench.acquireMutation.titleKey
        send(.liveMutation(action: action, runID: runID, id: id), operation: title)
    }

    func resetLiveMutations() {
        guard mutationResetIssue == nil, let runID = liveMutationGeneration else { return }
        send(.liveResetMutations(runID: runID), operation: DeadCellsWorkbench.resetMutations.titleKey)
    }

    var liveEquipmentGeneration: Int? { liveReady ? live?.runId : nil }
    var liveEquipment: [DeadCellsLiveEquipment] { liveReady ? live?.equipment ?? [] : [] }
    var selectedLiveEquipment: DeadCellsLiveEquipment? {
        selectedEquipmentSlot.flatMap(equippedItem(in:))
    }

    func equippedItem(in slot: DeadCellsEquipmentSlot) -> DeadCellsLiveEquipment? {
        liveEquipment.first { $0.slot == slot.rawValue }
    }

    func equipmentUnavailableReason(_ command: DeadCellsCommand, item: DeadCellsLiveEquipment?) -> TrainerTextToken? {
        guard liveReady else { return liveValueUnavailableReason }
        guard selectedEquipmentSlot != nil else { return .init(key: "deadcells.feature.equipment.chooseSlot") }
        guard let item else { return .init(key: "deadcells.feature.equipment.emptySlot") }
        guard item == selectedLiveEquipment else { return .init(key: "deadcells.live.staleItem") }
        if let issue = unavailableReason(command) { return issue }
        switch command {
        case .liveGearQuality:
            if item.slot == DeadCellsEquipmentSlot.amulet.rawValue {
                return .init(key: "deadcells.feature.equipment.amuletQualityUnavailable")
            }
            if item.legendary { return .init(key: "deadcells.feature.equipment.legendaryQualityUnavailable") }
            if !(0...3).contains(item.quality) { return .init(key: "deadcells.status.notAvailableInRun") }
        case .liveReforge:
            if item.slot == DeadCellsEquipmentSlot.amulet.rawValue {
                return .init(key: "deadcells.feature.equipment.amuletReforgeUnavailable")
            }
        case .liveMakeLegendary:
            if item.legendary { return .init(key: "deadcells.feature.equipment.alreadyLegendary") }
            if !item.canMakeLegendary { return .init(key: "deadcells.feature.equipment.legendaryUnavailable") }
        case .liveReplaceEquipment:
            if item.slot == DeadCellsEquipmentSlot.amulet.rawValue {
                return .init(key: "deadcells.feature.acquireEquipment.destinationUnavailable")
            }
            if liveReplacementChoices(for: item).isEmpty {
                return .init(key: "deadcells.feature.acquireEquipment.empty")
            }
        case .liveAffix:
            if compatibleLiveAffixes(for: item)?.isEmpty == true,
               !(item.affixes + item.inactiveAffixes).contains(where: { $0.category != "traits" }) {
                return .init(key: "deadcells.feature.equipment.noEditableModifiers")
            }
        default: break
        }
        return nil
    }

    func compatibleLiveAffixes(for item: DeadCellsLiveEquipment) -> [DeadCellsLiveChoice]? {
        guard liveEquipment.contains(item), let options = live?.compatibleAffixes,
              options.slot == item.slot, options.token == item.token else { return nil }
        return options.choices
    }

    func requestLiveAffixChoices(for item: DeadCellsLiveEquipment) {
        guard equipmentUnavailableReason(.liveAffix, item: item) == nil,
              let runID = liveEquipmentGeneration else { return }
        send(.liveAffix(action: "options", runID: runID, slot: item.slot, token: item.token, id: nil),
             operation: "deadcells.feature.equipment.loadModifiers", announceSuccess: false)
    }

    func performLiveAffix(_ action: String, id: String, item: DeadCellsLiveEquipment) {
        guard equipmentUnavailableReason(.liveAffix, item: item) == nil,
              let runID = liveEquipmentGeneration else { return }
        let operation = action == "remove" ? "deadcells.feature.equipment.removeModifier"
            : "deadcells.feature.equipment.addModifier"
        send(.liveAffix(action: action, runID: runID, slot: item.slot, token: item.token, id: id),
             operation: operation)
    }

    func setLiveGearLevel(_ level: Int, item: DeadCellsLiveEquipment) {
        guard (1...50).contains(level), level != item.level,
              equipmentUnavailableReason(.liveGearLevel, item: item) == nil,
              let runID = liveEquipmentGeneration else { return }
        send(.liveGearLevel(runID: runID, slot: item.slot, token: item.token, level: level),
             operation: DeadCellsWorkbench.gearLevel.titleKey)
    }

    func setLiveGearQuality(_ quality: Int, item: DeadCellsLiveEquipment) {
        guard (0...3).contains(quality), quality != item.quality,
              equipmentUnavailableReason(.liveGearQuality, item: item) == nil,
              let runID = liveEquipmentGeneration else { return }
        send(.liveGearQuality(runID: runID, slot: item.slot, token: item.token, quality: quality),
             operation: DeadCellsWorkbench.quality.titleKey)
    }

    func liveReplacementChoices(for item: DeadCellsLiveEquipment) -> [DeadCellsLiveChoice] {
        guard liveReady, liveEquipment.contains(item) else { return [] }
        let category: String
        switch item.slot {
        case "weapon1", "weapon2", "backpack": category = "weapon"
        case "skill1", "skill2": category = "skill"
        default: return []
        }
        return live?.replacementChoices?.filter { $0.category == category && $0.id != item.itemId } ?? []
    }

    func replaceLiveEquipment(_ id: String, level: Int, quality: Int, item: DeadCellsLiveEquipment) {
        guard (1...50).contains(level), (0...3).contains(quality), equipmentUnavailableReason(.liveReplaceEquipment, item: item) == nil,
              let runID = liveEquipmentGeneration,
              liveReplacementChoices(for: item).contains(where: { $0.id == id }) else { return }
        send(.liveReplaceEquipment(runID: runID, slot: item.slot, token: item.token, id: id, level: level, quality: quality),
             operation: DeadCellsWorkbench.acquireEquipment.titleKey)
    }

    func makeLiveEquipmentLegendary(_ item: DeadCellsLiveEquipment) {
        guard equipmentUnavailableReason(.liveMakeLegendary, item: item) == nil,
              let runID = liveEquipmentGeneration else { return }
        send(.liveMakeLegendary(runID: runID, slot: item.slot, token: item.token),
             operation: DeadCellsWorkbench.makeLegendary.titleKey)
    }

    func reforgeLiveEquipment(_ item: DeadCellsLiveEquipment) {
        guard equipmentUnavailableReason(.liveReforge, item: item) == nil,
              let runID = liveEquipmentGeneration else { return }
        send(.liveReforge(runID: runID, slot: item.slot, token: item.token),
             operation: DeadCellsWorkbench.reforge.titleKey)
    }

    var livePermanentRunes: DeadCellsLiveObservation.PermanentRunes? {
        liveReady ? live?.permanentRunes : nil
    }

    func runeGrantUnavailable(_ rune: DeadCellsLiveObservation.PermanentRunes.Grant) -> TrainerTextToken? {
        guard livePermanentRunes?.grants.contains(rune) == true, rune.choice != nil else {
            return liveValueUnavailableReason
        }
        if rune.owned { return TrainerTextToken(key: "deadcells.feature.unlockRune.alreadyOwned") }
        if !rune.available { return TrainerTextToken(key: "deadcells.status.notAvailableInRun") }
        return unavailableReason(.liveGrantRune)
    }

    func grantLiveRune(_ rune: DeadCellsLiveObservation.PermanentRunes.Grant) {
        guard runeGrantUnavailable(rune) == nil, let profile = livePermanentRunes,
              let runID = live?.runId else { return }
        send(.liveGrantRune(runID: runID, profileGeneration: profile.profileGeneration, runeID: rune.id),
             operation: DeadCellsWorkbench.unlockRune.titleKey)
    }

    var liveDiscoveryChoices: [DeadCellsLiveChoice]? {
        liveReady ? live?.blueprintDiscovery?.choices : nil
    }

    var blueprintDiscoveryUnavailable: TrainerTextToken? {
        livePermanentRunes != nil ? unavailableReason(.liveBlueprintDiscovery) : liveValueUnavailableReason
    }

    func loadDiscoverableBlueprints(_ function: DeadCellsDestination) {
        guard blueprintDiscoveryUnavailable == nil, let runID = live?.runId,
              let generation = livePermanentRunes?.profileGeneration else { return }
        send(.liveBlueprintDiscovery(runID: runID, profileGeneration: generation, id: nil),
             operation: function.titleKey + ".load", announceSuccess: false)
    }

    func discoverBlueprint(_ choice: DeadCellsLiveChoice, as function: DeadCellsDestination) {
        guard blueprintDiscoveryUnavailable == nil, let runID = live?.runId,
              let generation = livePermanentRunes?.profileGeneration,
              liveDiscoveryChoices?.contains(choice) == true else { return }
        send(.liveBlueprintDiscovery(runID: runID, profileGeneration: generation, id: choice.id),
             operation: function.titleKey)
    }

    var liveCollectorSelection: DeadCellsLiveObservation.CollectorSelection? {
        liveReady ? live?.collectorSelection : nil
    }

    var collectorUnavailable: TrainerTextToken? {
        guard liveReady else { return liveValueUnavailableReason }
        guard let selection = liveCollectorSelection, selection.choice != nil else {
            return .init(key: "deadcells.feature.collectorProgress.help")
        }
        if selection.unlocked { return .init(key: "deadcells.feature.collectorProgress.unlocked") }
        if !selection.available { return .init(key: "deadcells.status.notAvailableInRun") }
        return unavailableReason(.liveCompleteCollector)
    }

    func completeCollectorBlueprint() {
        guard collectorUnavailable == nil, let selection = liveCollectorSelection,
              let generation = livePermanentRunes?.profileGeneration, let runID = live?.runId else { return }
        send(.liveCompleteCollector(runID: runID, profileGeneration: generation, menuID: selection.menuID, id: selection.id),
             operation: DeadCellsWorkbench.collectorProgress.titleKey)
    }

    struct ProgressionOwner: Hashable {
        let run: UInt64
        let profile: Int?
    }

    var progressionOwner: ProgressionOwner {
        ProgressionOwner(run: runGeneration, profile: livePermanentRunes?.profileGeneration)
    }

    struct WardrobeOwner: Hashable {
        let progression: ProgressionOwner
        let witness: DeadCellsLiveObservation.WardrobeWitness?
        let menu: Int?
    }

    func wardrobeOwner(_ kind: DeadCellsWardrobeKind) -> WardrobeOwner {
        WardrobeOwner(progression: progressionOwner,
                      witness: live?.wardrobeWitness, menu: wardrobeSelection(for: kind)?.menuID)
    }

    func wardrobeSelection(for kind: DeadCellsWardrobeKind) -> DeadCellsLiveObservation.WardrobeSelection? {
        guard liveReady else { return nil }
        return switch kind {
        case .outfit: live?.outfitSelection
        case .head: live?.headSelection
        }
    }

    func wardrobeUnavailable(_ kind: DeadCellsWardrobeKind) -> TrainerTextToken? {
        liveReady ? unavailableReason(kind.command) : liveValueUnavailableReason
    }

    func loadWardrobe(_ kind: DeadCellsWardrobeKind) {
        guard wardrobeUnavailable(kind) == nil, let runID = live?.runId else { return }
        let request: DeadCellsRequest = switch kind {
        case .outfit: .liveOutfitOptions(runID: runID)
        case .head: .liveHeadOptions(runID: runID)
        }
        send(request, operation: kind.function.titleKey + ".load", announceSuccess: false)
    }

    func wearWardrobeChoice(_ id: String, kind: DeadCellsWardrobeKind) {
        guard wardrobeUnavailable(kind) == nil, let runID = live?.runId, let selection = wardrobeSelection(for: kind),
              let menuID = selection.menuID, id != selection.currentID,
              selection.choices.contains(where: { $0.id == id }) else { return }
        let request: DeadCellsRequest = switch kind {
        case .outfit: .liveWearOutfit(runID: runID, menuID: menuID, id: id)
        case .head: .liveWearHead(runID: runID, menuID: menuID, id: id)
        }
        send(request, operation: kind.function.titleKey)
    }

    func workbenchUnavailableReason(_ function: DeadCellsDestination) -> TrainerTextToken? {
        if DeadCellsCheats.runSettings.contains(where: { $0.id == function.id }) {
            return dropChanceUnavailableReason(function.id)
        }
        switch function.id {
        case "freezeTimer", "refillFlasks", "liftCurse", "clearMalaise", "addScroll", "revealMap", "activateTeleporters", "refreshShop",
             "teleportToExit", "restockShop":
            return runActionUnavailableReason(function.id)
        case "health": return liveValueUnavailableReason("life")
        case "cells": return liveValueUnavailableReason("cells")
        case "gold": return liveValueUnavailableReason("money")
        case "flasks": return liveValueUnavailableReason("healings")
        case "extraJumps": return liveValueUnavailableReason("extraJumps")
        case "brutality": return liveValue("brutalityTier") == nil ? liveValueUnavailableReason : nil
        case "tactics": return liveValue("tacticTier") == nil ? liveValueUnavailableReason : nil
        case "survival": return liveValue("survivalTier") == nil ? liveValueUnavailableReason : nil
        case "curse": return liveValueUnavailableReason("curseCounter")
        case "malaise": return liveValueUnavailableReason("heroInfection")
        case "levelTime": return liveValue("gameTimeS") == nil ? liveValueUnavailableReason : nil
        case "ammo":
            return liveReady && live?.ammunition?.isEmpty == false ? nil : liveValueUnavailableReason
        case "gameSpeed", "infiniteHealth":
            return desiredUnavailableReason
        case "cellsMultiplier": return cellsMultiplierUnavailableReason
        case "movementSpeed":
            return localMultiplierUnavailableReason(.movementSpeed)
        case "damageMultiplier":
            return localMultiplierUnavailableReason(.damageMultiplier)
        case "areaKills", "scrollFragments", "activeBossCells", "bossStemCells", "recyclingLevel", "goldReservesLevel":
            return liveValue(function.id) == nil ? liveValueUnavailableReason : nil
        case "unlockRune":
            guard let runes = livePermanentRunes else { return liveValueUnavailableReason }
            if runes.grants.contains(where: { runeGrantUnavailable($0) == nil }) { return nil }
            return runes.grants.first.map { runeGrantUnavailable($0) } ?? liveValueUnavailableReason
        case "forgeLevel":
            return liveValue("forgeInvestedPlus") == nil ? liveValueUnavailableReason : nil
        case "removeMutation": return mutationRemovalIssue
        case "acquireMutation": return mutationAdditionIssue
        case "resetMutations": return mutationResetIssue
        case "makeLegendary": return equipmentUnavailableReason(.liveMakeLegendary, item: selectedLiveEquipment)
        case "reforge": return equipmentUnavailableReason(.liveReforge, item: selectedLiveEquipment)
        case "unlockBlueprint", "unlockOutfit": return blueprintDiscoveryUnavailable
        case "collectorProgress": return collectorUnavailable
        case "wearOutfit":
            return wardrobeUnavailable(.outfit)
        case "wearHead":
            return wardrobeUnavailable(.head)
        case "quality": return equipmentUnavailableReason(.liveGearQuality, item: selectedLiveEquipment)
        case "setModifier": return equipmentUnavailableReason(.liveAffix, item: selectedLiveEquipment)
        case "gearLevel": return equipmentUnavailableReason(.liveGearLevel, item: selectedLiveEquipment)
        case "acquireEquipment": return equipmentUnavailableReason(.liveReplaceEquipment, item: selectedLiveEquipment)
        default:
            if DeadCellsCheats.catalog.definition(id: function.id)?.kind == .toggle {
                return liveToggleUnavailableReason(function.id)
            }
            preconditionFailure("Missing workbench availability for \(function.id)")
        }
    }
}
