import Foundation
import Observation
import TrainerCore

@MainActor
@Observable
final class HadesBoonSelection {
    private(set) var traits: [HadesCurrentTrait] = []
    private(set) var canOpenSellTraits = false

    private(set) var catalog: [HadesCatalogEntry] = []

    var catalogIssue: TrainerTextToken?

    /// Exactly one session-scoped row controls acquisition rarity/level.
    var exactAcquisitionQuery = ""
    var selectedExactTrait = ""
    var selectedChaosBlessing = ""
    var selectedChaosCurse = ""
    var acquisitionRarity = "Heroic"
    var acquisitionLevel = "1"
    var acquisitionEncounters = "3"
    private(set) var acquisitionTarget: HadesAcquisitionTarget = .exact
    private(set) var acquisitionRarityAdjustment: TrainerOrderedOptionResolution.Adjustment = .none
    @ObservationIgnored private var resolvedAcquisitionSignature: String?
    @ObservationIgnored private var acquisitionLevelIdentity: String?

    func applyCatalog(_ decoded: HadesCatalogPayload) {
        catalog = decoded.catalog
        resolvedAcquisitionSignature = nil
        if !catalog.contains(where: { $0.id == selectedChaosBlessing && $0.kind == "chaos" }) {
            selectedChaosBlessing = catalog.first { $0.kind == "chaos" }?.id ?? ""
        }
        if !catalog.contains(where: { $0.id == selectedChaosCurse && $0.kind == "curse" }) {
            selectedChaosCurse = catalog.first { $0.kind == "curse" }?.id ?? ""
        }
    }

    func apply(_ state: HadesObservation, ready: Bool) {
        traits = ready ? state.traits ?? [] : []
        canOpenSellTraits = ready && (state.canOpenSellTraits ?? false)
    }

    func clearRuntime() {
        traits = []
        canOpenSellTraits = false
    }

    private func matchesExactAcquisitionQuery(_ entry: HadesCatalogEntry) -> Bool {
        entry.kind != "curse" && entry.kind != "chaos" && entry.matches(exactAcquisitionQuery)
    }

    var filteredExactAcquisitionTraits: [HadesCatalogEntry] {
        catalog.filter(matchesExactAcquisitionQuery)
    }

    func acquisitionOption(_ target: HadesAcquisitionTarget) -> HadesCatalogEntry? {
        switch target {
        case .exact:
            return catalog.first { $0.id == selectedExactTrait && matchesExactAcquisitionQuery($0) }
        case .chaos:
            return catalog.first { $0.id == selectedChaosBlessing && $0.kind == "chaos" }
        }
    }

    var acquisitionRarityOptions: [String] { acquisitionOption(acquisitionTarget)?.rarities ?? [] }
    var acquisitionSupportsLevel: Bool {
        acquisitionTarget == .exact && acquisitionOption(.exact)?.supportsLevel == true
    }
    var acquisitionAllowsCallerRarity: Bool { !acquisitionRarityOptions.isEmpty }

    func selectAcquisitionRarity(_ rarity: String) {
        guard acquisitionRarityOptions.contains(rarity) else { return }
        acquisitionRarity = rarity
        acquisitionRarityAdjustment = .none
    }

    /// Revalidate before applying, including a hotkey invoked from the other
    /// action. An adjusted value must be visible before the next one-shot.
    @discardableResult
    func activateAcquisition(_ target: HadesAcquisitionTarget, confirmationRequired: Bool = false) -> Bool {
        let previousTarget = acquisitionTarget
        acquisitionTarget = target
        guard let option = acquisitionOption(target) else {
            acquisitionRarityAdjustment = .none
            resolvedAcquisitionSignature = nil
            return false
        }
        let signature = [
            target.rawValue, option.id, option.rarities.joined(separator: ","),
            target == .chaos ? selectedChaosCurse : ""
        ].joined(separator: "|")
        // A number draft belongs to a particular acquisition target. A new
        // catalog observation for the same target must not clear a focused
        // edit; switching target identity must reset its level before Apply.
        let levelIdentity = target.rawValue + "|" + option.id
        if acquisitionLevelIdentity != levelIdentity {
            if acquisitionLevelIdentity != nil { acquisitionLevel = "1" }
            acquisitionLevelIdentity = levelIdentity
        }
        let changed = previousTarget != target || resolvedAcquisitionSignature != signature
        let resolved = TrainerOrderedOptionReconciler.resolve(
            previous: acquisitionRarity.isEmpty ? nil : acquisitionRarity,
            supported: option.rarities,
            preferredOrder: ["Common", "Rare", "Epic", "Heroic", "Duo", "Legendary"]
        )
        if let rarity = resolved.option { acquisitionRarity = rarity }
        if changed { acquisitionRarityAdjustment = resolved.adjustment }
        resolvedAcquisitionSignature = signature
        return !(confirmationRequired && changed && resolved.requiresVisibleConfirmation)
    }

    fileprivate var selectedAcquisitionRarity: String? {
        let options = acquisitionRarityOptions
        return options.contains(acquisitionRarity) ? acquisitionRarity : nil
    }

    fileprivate func isPersistentEquipmentTrait(_ traitID: String) -> Bool {
        guard let kind = catalog.first(where: { $0.id == traitID })?.kind else { return false }
        return HadesScenePolicy.isEquipment(kind)
    }
}

extension HadesModel {
    var traitActionUnavailableReason: TrainerTextToken? {
        liveEditUnavailableReason ?? (boons.traits.isEmpty ? TrainerTextToken(key: "hades.emptyTraits") : nil)
    }

    var canOpenSellTraitsAction: Bool { shortcutUnavailableReason(.openSellTraits) == nil }

    var canAcquireExactTrait: Bool { canMutate && canQueueAnotherSpawn }

    @discardableResult
    func acquireSelectedTrait(completion: ((Bool) -> Void)? = nil) -> Bool {
        guard canAcquireExactTrait,
              let trait = boons.acquisitionOption(.exact), trait.acquirable != false,
              boons.activateAcquisition(.exact, confirmationRequired: true),
              let rarity = boons.selectedAcquisitionRarity else { return false }
        let level: Int
        if trait.supportsLevel {
            guard let amount = TrainerCountField.integer(boons.acquisitionLevel, bounds: 1...100) else { return false }
            level = amount
        } else {
            level = 1
        }
        return sendToHero(
            .addTrait(trait: trait.id, rarity: rarity, level: level),
            target: target, operation: "hades.shortcut.acquireExactBoon", repeatableSpawn: true,
            warnIfRunOwned: !boons.isPersistentEquipmentTrait(trait.id), completion: completion
        )
    }

    @discardableResult
    func acquireSelectedChaosPair(completion: ((Bool) -> Void)? = nil) -> Bool {
        guard canMutate && canAcceptRuntimeAction,
              let blessing = boons.acquisitionOption(.chaos), blessing.acquirable != false,
              boons.catalog.contains(where: { $0.id == boons.selectedChaosCurse && $0.kind == "curse" }),
              boons.activateAcquisition(.chaos, confirmationRequired: true),
              let rarity = boons.selectedAcquisitionRarity,
              let encounters = TrainerCountField.integer(boons.acquisitionEncounters, bounds: 1...100) else { return false }
        return sendToHero(
            .addChaosPair(blessing: blessing.id, curse: boons.selectedChaosCurse, rarity: rarity, encounters: encounters),
            target: target, operation: "hades.shortcut.acquireChaosPair", warnIfRunOwned: true, completion: completion
        )
    }

    @discardableResult
    func openSellTraits(completion: ((Bool) -> Void)? = nil) -> Bool {
        guard canOpenSellTraitsAction else { return false }
        return sendToHero(.openSellTraits, target: target, operation: "hades.shortcut.openPurgingPool", completion: completion)
    }

    func updateTrait(_ trait: HadesCurrentTrait, rarity: String, level: Int, target: HadesHeroTarget?) {
        sendToHero(
            .updateTrait(instanceID: trait.instanceId, rarity: rarity, level: level),
            target: target, operation: "hades.operation.changeBoon",
            warnIfRunOwned: !boons.isPersistentEquipmentTrait(trait.name)
        )
    }
    func removeTrait(_ trait: HadesCurrentTrait) {
        sendToHero(
            .removeTrait(instanceID: trait.instanceId),
            target: target, operation: "hades.operation.removeBoon",
            warnIfRunOwned: !boons.isPersistentEquipmentTrait(trait.name)
        )
    }

    func setTraitUses(_ trait: HadesCurrentTrait, uses: Int, target: HadesHeroTarget?) {
        let removesPersistentEquipment = uses == 0 && trait.canExpire == true
            && boons.isPersistentEquipmentTrait(trait.name)
        sendToHero(
            .setTraitUses(instanceID: trait.instanceId, uses: uses),
            target: target, operation: "hades.remainingUses",
            warnIfRunOwned: !removesPersistentEquipment
        )
    }
    func expireTrait(_ trait: HadesCurrentTrait) {
        sendToHero(
            .expireTrait(instanceID: trait.instanceId),
            target: target,
            operation: trait.blessing == nil ? "hades.operation.expireBoon" : "hades.activateBlessing",
            warnIfRunOwned: !boons.isPersistentEquipmentTrait(trait.name)
        )
    }
    func refreshTrait(_ trait: HadesCurrentTrait) {
        sendToHero(
            .refreshTrait(instanceID: trait.instanceId),
            target: target, operation: "hades.refreshEffect",
            warnIfRunOwned: true
        )
    }
}
