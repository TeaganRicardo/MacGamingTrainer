import Foundation
import Observation
import TrainerCore

@MainActor
@Observable
final class HadesResourceBalances {
    @ObservationIgnored var activeResourceStatusRequestID: UUID?
    private(set) var resourceBalanceRevisions: [String: UInt64] = [:]

    /// Last observed resource balances, independently of live save readiness.
    private(set) var resources: [String: Double] = [:]
    private(set) var resourceLocks: [String: Int] = [:]

    func apply(_ state: HadesObservation, resourcesReady: Bool, hadReadyResources: Bool,
               changedProcess: Bool, lastResources: [String: Double]?) {
        let balances = (resourcesReady ? state.resources : lastResources) ?? [:]
        // Refresh may update a suspended draft's comparison value. A mutation
        // invalidates only the amount whose observed balance actually changed.
        let retiredSave = changedProcess || !resourcesReady
        if hadReadyResources && (retiredSave || balances != resources) {
            for (id, previous) in resources {
                if retiredSave || balances[id] == nil
                    || (activeResourceStatusRequestID == nil && balances[id] != previous) {
                    resourceBalanceRevisions[id, default: 0] &+= 1
                }
            }
        }
        resources = balances
        resourceLocks = state.resourceLocks ?? [:]
    }

    func applyPreferences(_ state: HadesObservation) {
        resourceLocks = state.resourceLocks ?? resourceLocks
    }

    func clearRuntime() {
        resources = [:]
    }
}

extension HadesTrainerModel {
    /// Permanent resources follow the loaded save, not the Hero.
    private var resourceMutationUnavailableReason: TrainerTextToken? {
        if let reason = intentUnavailableReason { return reason }
        if !connected { return TrainerTextToken(key: "hades.error.notConnected") }
        return resourcesReady ? nil : TrainerTextToken(key: "hades.error.resourcesNotReady")
    }
    var canMutateResources: Bool { resourceMutationUnavailableReason == nil }
    var resourceEditorPresentationReason: TrainerTextToken? {
        resourceMutationUnavailableReason ?? (settingPause.visiblyBlocked || balances.resources.isEmpty ? Self.workbenchUnavailable : nil)
    }
    var resourceEditorUnavailableReason: TrainerTextToken? {
        resourceMutationUnavailableReason ?? (busy || pendingBlockingRequests != 0 || balances.resources.isEmpty
            ? Self.workbenchUnavailable : nil)
    }
    // A busy field cannot submit, but the loaded save still owns its draft.
    var preservesResourceDraft: Bool { canMutateResources && !balances.resources.isEmpty }

    func resourceDraftGeneration(for id: String) -> UInt64 {
        runtimeOwnerGeneration &+ (balances.resourceBalanceRevisions[id] ?? 0)
    }

    func setResource(_ resource: String, value: Double) {
        guard resourceEditorUnavailableReason == nil, balances.resources[resource] != nil else { return }
        send(.setResource(resource: resource, value: value), operation: "hades.resources")
    }
    func lockResource(_ resource: String, locked: Bool) {
        guard resourceEditorUnavailableReason == nil, balances.resources[resource] != nil else { return }
        send(.lockResource(resource: resource, locked: locked), operation: "hades.resources")
    }

    func gainResource(_ resource: String, amount: Double, target: HadesHeroTarget?) {
        sendToHero(
            .gainResource(resource: resource, amount: amount),
            target: target,
            operation: "hades.gainResource",
            warnIfRunOwned: resource == "Money" && !values.moneyLocked
        )
    }
}
