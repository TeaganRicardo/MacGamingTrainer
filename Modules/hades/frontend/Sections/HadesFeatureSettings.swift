import Foundation
import Observation
import TrainerCore

@Observable
fileprivate final class HadesFeatureState {
    var value: HadesFeatureValue?
    var active = false
    var dormant = false
    /// Queued toggles; each request settles only its own entry.
    var pending: TrainerDesiredIntents<Bool>?
}

struct PendingGameSpeed: Equatable {
    let requestID: UUID
    let value: Double
    let requiresTrustedTarget: Bool
}

fileprivate struct BoonRarityIntent: Equatable {
    let target: String
    let forceLegendary: Bool
    let forceDuo: Bool
}

@MainActor
@Observable
final class HadesFeatureSettings {
    // The stable index is not observed. Each feature supplies its own observation boundary.
    private let featureStates = Dictionary(uniqueKeysWithValues: HadesFeature.allCases.map { ($0, HadesFeatureState()) })
    /// Outstanding speed requests in submission order. Keep earlier requests
    /// until they settle in case the backend refuses a later submission.
    var pendingGameSpeedIntents: [PendingGameSpeed] = []
    fileprivate var pendingBoonRarityIntents: TrainerDesiredIntents<BoonRarityIntent>?

    private(set) var boonRarityTarget = "Heroic"
    private(set) var boonForceLegendary = false
    private(set) var boonForceDuo = false

    fileprivate func featureState(_ feature: HadesFeature) -> HadesFeatureState { featureStates[feature]! }
    func observedFeature(_ feature: HadesFeature) -> HadesFeatureValue? { featureState(feature).value }
    func isEnabled(_ feature: HadesFeature) -> Bool {
        let state = featureState(feature)
        return state.pending?.visible ?? state.value?.bool ?? false
    }
    func isActive(_ feature: HadesFeature) -> Bool { featureState(feature).active }
    func isDormant(_ feature: HadesFeature) -> Bool { featureState(feature).dormant }
    func number(_ feature: HadesFeature) -> Double {
        if feature == .gameSpeed, let pending = pendingGameSpeedIntents.last { return pending.value }
        return observedFeature(feature)?.number ?? feature.neutralValue
    }

    var effectiveBoonRarityTarget: String { pendingBoonRarityIntents?.visible.target ?? boonRarityTarget }
    var effectiveBoonForceLegendary: Bool { pendingBoonRarityIntents?.visible.forceLegendary ?? boonForceLegendary }
    var effectiveBoonForceDuo: Bool { pendingBoonRarityIntents?.visible.forceDuo ?? boonForceDuo }

    func clearPending() {
        for state in featureStates.values { state.pending = nil }
        pendingGameSpeedIntents.removeAll()
        pendingBoonRarityIntents = nil
    }

    func clearRuntime() {
        for state in featureStates.values {
            state.active = false
            state.dormant = false
        }
    }

    func reset() {
        let speedState = featureState(.gameSpeed)
        if let speed = speedState.value?.gameSpeedIntent() { speedState.value = speed }
        clearRuntime()
    }

    func apply(_ state: HadesObservation, waiting: Bool, isFeatureOwnerReady: (HadesFeature) -> Bool) {
        for (feature, projection) in featureStates {
            let value = state.features?[feature.rawValue]
            if !waiting || value != nil { projection.value = value }
            let ready = isFeatureOwnerReady(feature)
            projection.active = ready && state.activeFeatures?[feature.rawValue] == true
            projection.dormant = ready && state.dormantFeatures?[feature.rawValue] == true
        }
        applyRarity(state)
    }

    private func applyRarity(_ state: HadesObservation) {
        boonRarityTarget = state.boonRarityTarget ?? boonRarityTarget
        boonForceLegendary = state.boonForceLegendary ?? boonForceLegendary
        boonForceDuo = state.boonForceDuo ?? boonForceDuo
    }

    func applyDurableIntent(_ state: HadesObservation, detached: Bool) {
        let speedState = featureState(.gameSpeed)
        // The adapter always reports desired speed from preferences, even in a live snapshot.
        let speed = state.features?[HadesFeature.gameSpeed.rawValue]?.gameSpeedIntent(preservingRuntimeFrom: speedState.value)
        if detached {
            // A detached reply can omit preferences. Retain existing values for those fields.
            for (feature, projection) in featureStates {
                if let value = feature == .gameSpeed ? speed : state.features?[feature.rawValue] {
                    projection.value = value
                }
            }
            applyRarity(state)
        } else if let speed {
            speedState.value = speed
        }
    }
}

extension HadesModel {
    var forcedRarityUnavailableReason: TrainerTextToken? {
        intentUnavailableReason ?? (settings.isEnabled(.boonRarityEnabled) ? nil : Self.workbenchUnavailable)
    }

    func isFeatureOwnerReady(_ feature: HadesFeature) -> Bool {
        switch feature {
        case .resourceMultiplierEnabled, .resourceMultiplier: resourcesReady
        default: heroReady
        }
    }

    /// Hades I observations of one feature intent in the shared Core phase model.
    /// The verified game image supports every feature. Readiness follows the feature's runtime owner.
    func featurePresentation(_ feature: HadesFeature) -> TrainerFeaturePresentation {
        TrainerFeaturePresentation(
            enabled: settings.isEnabled(feature),
            supported: true,
            connected: connected,
            active: settings.isActive(feature),
            dormant: settings.isDormant(feature),
            activationPending: isFeatureOwnerReady(feature) && settings.featureState(feature).pending != nil,
            canActivate: isFeatureOwnerReady(feature),
            canEditDesired: canEditIntent,
            unavailableReason: intentUnavailableReason
        )
    }

    func setBoonRarityTarget(_ target: String) {
        setBoonRarity(
            target: target,
            forceLegendary: settings.effectiveBoonForceLegendary,
            forceDuo: settings.effectiveBoonForceDuo
        )
    }
    func setBoonForceLegendary(_ enabled: Bool) {
        setBoonRarity(
            target: settings.effectiveBoonRarityTarget,
            forceLegendary: enabled,
            forceDuo: settings.effectiveBoonForceDuo
        )
    }
    func setBoonForceDuo(_ enabled: Bool) {
        setBoonRarity(
            target: settings.effectiveBoonRarityTarget,
            forceLegendary: settings.effectiveBoonForceLegendary,
            forceDuo: enabled
        )
    }
    func setBoonRarity(target: String, forceLegendary: Bool, forceDuo: Bool, completion: ((Bool) -> Void)? = nil) {
        guard canEditIntent, ["Common", "Rare", "Epic", "Heroic"].contains(target) else {
            completion?(false)
            return
        }
        let requestID = TrainerDesiredIntents.enqueue(
            .init(target: target, forceLegendary: forceLegendary, forceDuo: forceDuo),
            in: &settings.pendingBoonRarityIntents,
            acknowledged: .init(target: settings.boonRarityTarget, forceLegendary: settings.boonForceLegendary, forceDuo: settings.boonForceDuo)
        )
        send(
            .setBoonRarity(target: target, forceLegendary: forceLegendary, forceDuo: forceDuo),
            operation: "hades.boonRarityEnabled"
        ) { [weak self] ok in
            if let self { TrainerDesiredIntents.settle(requestID, in: &self.settings.pendingBoonRarityIntents) }
            completion?(ok)
        }
    }

    func setFeature(_ feature: HadesFeature, value: Any, announceSuccess: Bool = true,
                    reply: ((BackendReply) -> Void)? = nil, completion: ((Bool) -> Void)? = nil) {
        guard canEditIntent else {
            completion?(false)
            return
        }
        let requestID = UUID()
        // The observed value stays in the feature state; a queued toggle only
        // decides what the control shows until its own request settles.
        if feature.isToggle, let enabled = value as? Bool {
            let state = settings.featureState(feature)
            let accepted = state.value?.bool ?? false
            TrainerDesiredIntents.enqueue(enabled, in: &state.pending, acknowledged: accepted, id: requestID)
        }
        let speedIntent = feature == .gameSpeed ? (value as? Double).map { (requestID, $0) } : nil
        send(.setFeature(feature: feature.rawValue, value: value), reply: reply, operation: feature.key,
             announceSuccess: announceSuccess, speedIntent: speedIntent) { [weak self] ok in
            // The reply has been projected; only this request's intent retires.
            if let self {
                if feature.isToggle {
                    TrainerDesiredIntents.settle(requestID, in: &self.settings.featureState(feature).pending)
                }
                if feature == .gameSpeed,
                   let index = self.settings.pendingGameSpeedIntents.firstIndex(where: { $0.requestID == requestID }) {
                    self.settings.pendingGameSpeedIntents.remove(at: index)
                }
            }
            completion?(ok)
        }
    }
}
