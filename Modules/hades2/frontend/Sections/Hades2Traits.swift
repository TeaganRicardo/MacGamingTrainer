import Foundation
import Observation
import TrainerCore

@MainActor
@Observable
final class Hades2Traits {
    /// Current-run trait/buff inventory, projected from live runtime state.
    var currentRunTraits: [CurrentRunTrait] = []
    var selectedManagedTraitID = ""
    var selectedManagedTrait: CurrentRunTrait? {
        currentRunTraits.first { $0.id == selectedManagedTraitID }
    }
    /// The identity scope the runtime reported, so the UI never implies a
    /// durable identifier the runtime has not proven.
    var currentRunTraitScope: CurrentRunTraitScope = .currentRun

    func retire() {
        selectedManagedTraitID = ""
        currentRunTraits = []
        currentRunTraitScope = .currentRun
    }

    func applyObservation(_ patch: Hades2StatePatch) {
        if let value = patch.currentRunTraits { currentRunTraits = value }
        if let value = patch.currentRunTraitIdentityScope {
            // Keep the identity scope reported by the current runtime.
            currentRunTraitScope = CurrentRunTraitScope(
                identityScope: value,
                isPersistent: patch.currentRunTraitIdentityPersistent ?? false
            )
        }
    }
}

extension Hades2TrainerModel {
    var canSelectManagedTrait: Bool {
        !waitingForForegroundScene(.traits) && !traits.currentRunTraits.isEmpty
    }

    var canMutateTraits: Bool { canMutateTraits(for: .admission) }
    func canMutateTraits(for use: Availability) -> Bool {
        connected && capabilities["traitMutation"] == true && permitsSceneAction(use, observing: .traits) && !exiting
    }
    var openSellTraitsUnavailable: TrainerTextToken? { openSellTraitsUnavailable(for: .admission) }
    func openSellTraitsUnavailable(for use: Availability) -> TrainerTextToken? {
        guard connected, !exiting else { return presentation("hades2.workbench.unavailable") }
        guard capabilities["sellTraits"] == true else { return presentation("hades2.error.sellNeedsTraitOwner") }
        return permitsSceneAction(use, observing: .traits) ? nil : presentation("hades2.workbench.unavailable")
    }
    var canOpenSellTraits: Bool { openSellTraitsUnavailable == nil }
    @discardableResult
    func openSellTraits() -> Bool {
        guard canOpenSellTraits else { return false }
        send(
            .openSellTraits,
            title: "hades2.receipt.openPurgingPool",
            announceSuccess: false
        )
        return true
    }

    private func currentTrait(matching selection: CurrentRunTrait) -> CurrentRunTrait? {
        guard canMutateTraits else { return nil }
        // A rendered row can outlive its run or its observed value. Match the
        // opaque owner and the expected mutation fields, not its display text.
        return traits.currentRunTraits.first { trait in
            trait.generationID.utf8.elementsEqual(selection.generationID.utf8)
                && trait.runID.utf8.elementsEqual(selection.runID.utf8)
                && trait.instanceID.utf8.elementsEqual(selection.instanceID.utf8)
                && trait.name.utf8.elementsEqual(selection.name.utf8)
                && trait.family == selection.family
                && trait.level == selection.level
                && trait.rarity == selection.rarity
                && trait.sameNameCount == selection.sameNameCount
                && trait.remainingUses == selection.remainingUses
                && trait.lifecycleState == selection.lifecycleState
                && trait.linkedTrait == selection.linkedTrait
                && trait.removalScopeAllMatching == selection.removalScopeAllMatching
        }
    }

    func setTraitLevel(_ selection: CurrentRunTrait, targetLevel: String) {
        guard let trait = currentTrait(matching: selection), trait.canIncreaseLevel else { return }
        let trimmed = targetLevel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let level = Int(trimmed), level > trait.level, level <= 999_999 else { return }
        send(
            .setTraitLevel(trait, targetLevel: level),
            title: "hades2.receipt.traitLevelAction",
            titleArguments: [trait.displayName],
            announceSuccess: false
        )
    }

    func setTraitRarity(_ selection: CurrentRunTrait, rarity: String) {
        guard let trait = currentTrait(matching: selection), trait.canSetRarity,
              trait.availableRarities.contains(rarity), rarity != trait.rarity else { return }
        send(
            .setTraitRarity(trait, rarity: rarity),
            title: "hades2.receipt.traitRarityAction",
            titleArguments: [trait.displayName],
            announceSuccess: false
        )
    }

    func setTraitRemainingUses(_ selection: CurrentRunTrait, targetRemainingUses: String) {
        guard let trait = currentTrait(matching: selection), trait.canSetRemainingUses else { return }
        let trimmed = targetRemainingUses.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let uses = Int(trimmed), (1...999_999).contains(uses),
              trait.remainingUses != Double(uses) else { return }
        send(
            .setTraitRemainingUses(trait, targetRemainingUses: uses),
            title: "hades2.receipt.traitDurationAction",
            titleArguments: [trait.displayName],
            announceSuccess: false
        )
    }

    func expireTrait(_ selection: CurrentRunTrait) {
        guard let trait = currentTrait(matching: selection), trait.canExpire else { return }
        send(
            .expireTrait(trait),
            title: "hades2.receipt.traitExpiryAction",
            titleArguments: [trait.displayName],
            announceSuccess: false
        )
    }

    /// Remove the observed live target through the capability selected by the
    /// Hades runtime. Ordinary boonCatalog.boons use exact instance teardown; special
    /// lifecycle actions retain their game-owned cancellation/owner semantics.
    func removeTrait(_ selection: CurrentRunTrait) {
        guard let trait = currentTrait(matching: selection), trait.canRemove else { return }
        send(
            .removeTrait(trait),
            title: "hades2.receipt.traitRemoveAction",
            announceSuccess: false
        )
    }

    func advanceTraitLifecycle(_ selection: CurrentRunTrait) {
        guard let trait = currentTrait(matching: selection), trait.canAdvanceLifecycle else { return }
        send(
            .advanceTraitLifecycle(trait),
            title: "hades2.receipt.traitLifecycleAction",
            titleArguments: [trait.displayName],
            announceSuccess: false
        )
    }
}
