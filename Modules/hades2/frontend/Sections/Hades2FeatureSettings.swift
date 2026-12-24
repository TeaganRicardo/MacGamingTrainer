import Foundation
import Observation
import TrainerCore

@MainActor
@Observable
final class Hades2FeatureSettings {
    fileprivate struct BoonRarityIntent: Equatable {
        var target: String
        var forceLegendary: Bool
        var forceDuo: Bool

        mutating func apply(_ observed: Hades2BoonRaritySnapshot) {
            target = observed.target ?? target
            forceLegendary = observed.forceLegendary ?? forceLegendary
            forceDuo = observed.forceDuo ?? forceDuo
        }
    }
    fileprivate var pendingFeatureIntents: [Hades2FeatureKey: TrainerDesiredIntents<Bool>] = [:]
    @ObservationIgnored fileprivate var pendingBoonRarity: TrainerDesiredIntents<BoonRarityIntent>?
    fileprivate struct PendingGameSpeedIntent {
        let requestID: UUID
        let value: Double
        let requiresTrustedTarget: Bool
    }
    fileprivate var pendingGameSpeedIntents: [PendingGameSpeedIntent] = []
    private(set) var runtimeIssuePresentations: [Hades2RuntimeIssuePresentation] = []
    @ObservationIgnored private var runtimeFeatureErrors: [String: String] = [:]
    @ObservationIgnored private var runtimeFeaturePresentationTokens: [String: TrainerTextToken] = [:]
    var activeFeatures: [String: Bool] = [:]
    var dormantFeatures: [String: Bool] = [:]
    var featureSupport: [String: Bool] = [:]
    var invincibility = false
    var infiniteHealth = false
    var infiniteMana = false
    var infiniteMoney = false
    var infiniteRerolls = false
    var instantCastCooldown = false
    var hexAlwaysReady = false
    var infiniteAmmo = false
    var autoMiniGames = false
    var boonRarityEnabled = false
    var forceEnableRerolls = false
    var damageMultiplier = Hades2MultiplierKey.damageMultiplier.defaultValue
    // The backend reports the durable desired speed, not a live speed observation.
    private var acknowledgedGameSpeed = Hades2MultiplierKey.gameSpeed.defaultValue
    var gameSpeed: Double { pendingGameSpeedIntents.last?.value ?? acknowledgedGameSpeed }
    var boonRarityTarget = "Heroic"
    // These wire keys now mean force one currently eligible special boon
    // into the native three-choice pool.
    var boonForceLegendary = false
    var boonForceDuo = false
    var moneyMultiplier = Hades2MultiplierKey.moneyMultiplier.defaultValue
    var moneyMultiplierEnabled = false
    var resourceMultiplier = Hades2MultiplierKey.resourceMultiplier.defaultValue
    var resourceMultiplierEnabled = false

    fileprivate var boonRarityIntent: BoonRarityIntent {
        get {
            BoonRarityIntent(target: boonRarityTarget, forceLegendary: boonForceLegendary, forceDuo: boonForceDuo)
        }
        set {
            boonRarityTarget = newValue.target
            boonForceLegendary = newValue.forceLegendary
            boonForceDuo = newValue.forceDuo
        }
    }

    func retireWorker() {
        for (key, intents) in pendingFeatureIntents {
            self[keyPath: key.modelKeyPath] = intents.acknowledged
        }
        pendingFeatureIntents.removeAll()
        if let pendingBoonRarity { boonRarityIntent = pendingBoonRarity.acknowledged }
        pendingBoonRarity = nil
        pendingGameSpeedIntents.removeAll()
    }

    func retireIssues() {
        runtimeIssuePresentations = []
        runtimeFeatureErrors = [:]
        runtimeFeaturePresentationTokens = [:]
    }

    func applyDesired(_ patch: Hades2StatePatch) {
        if let desired = patch.desiredFeatures {
            for (key, value) in desired {
                if var intents = pendingFeatureIntents[key] {
                    intents.acknowledged = value
                    pendingFeatureIntents[key] = intents
                } else {
                    self[keyPath: key.modelKeyPath] = value
                }
            }
        }
        if let value = patch.gameSpeed { acknowledgedGameSpeed = value }
        if let value = patch.damageMultiplier { damageMultiplier = value }
        if let value = patch.moneyMultiplier { moneyMultiplier = value }
        if let value = patch.resourceMultiplier { resourceMultiplier = value }
        if let rarity = patch.boonRarity {
            if var intents = pendingBoonRarity {
                intents.acknowledged.apply(rarity)
                pendingBoonRarity = intents
            } else {
                var observed = boonRarityIntent
                observed.apply(rarity)
                boonRarityIntent = observed
            }
        }
    }

    func applyIssues(_ patch: Hades2StatePatch) {
        if patch.featureErrors.isPresent {
            runtimeFeatureErrors = patch.featureErrors.value ?? [:]
        }
        if patch.featureErrorPresentations.isPresent {
            runtimeFeaturePresentationTokens = (patch.featureErrorPresentations.value ?? [:]).reduce(
                into: [String: TrainerTextToken]()
            ) { result, entry in
                result[entry.key] = TrainerTextToken(
                    key: entry.value.key,
                    arguments: entry.value.arguments
                )
            }
        }
        if patch.featureErrors.isPresent || patch.featureErrorPresentations.isPresent {
            runtimeIssuePresentations = Self.projectIssues(errors: runtimeFeatureErrors, tokens: runtimeFeaturePresentationTokens)
        }
    }

    private static func projectIssues(
        errors: [String: String], tokens: [String: TrainerTextToken]
    ) -> [Hades2RuntimeIssuePresentation] {
        // The backend supplies a registry presentation for every resident
        // feature failure; its raw runtime text is diagnostic only and stays a
        // defensive fallback. Presentations override the same feature so a
        // Core-owned Host key never becomes an opaque argument in a sentence.
        var entries = errors.compactMap { featureID, message -> Hades2RuntimeIssuePresentation? in
            guard !message.isEmpty else { return nil }
            return Hades2RuntimeIssuePresentation(
                featureID: featureID,
                token: TrainerTextToken(key: message)
            )
        }
        for (featureID, token) in tokens where !token.key.isEmpty {
            entries.removeAll { $0.featureID == featureID }
            entries.append(Hades2RuntimeIssuePresentation(featureID: featureID, token: token))
        }
        return entries.sorted { $0.featureID < $1.featureID }
    }
}

extension Hades2TrainerModel {
    func supportsFeature(_ key: Hades2FeatureKey) -> Bool { settings.featureSupport[key.rawValue] ?? true }
    func featureUnavailableReason(_ key: Hades2FeatureKey) -> TrainerTextToken? {
        guard supportsFeature(key) else { return presentation("hades2.workbench.unsupported") }
        guard !exiting else { return presentation("hades2.workbench.unavailable") }
        return desiredEditUnavailableReason
    }

    func isFeatureActivationPending(_ key: Hades2FeatureKey) -> Bool { settings.pendingFeatureIntents[key] != nil }
    func desiredFeatureEnabled(_ key: Hades2FeatureKey) -> Bool {
        settings[keyPath: key.modelKeyPath]
    }

    func isFeatureEnabled(_ key: Hades2FeatureKey) -> Bool {
        settings[keyPath: key.modelKeyPath]
    }

    func feature(_ key: Hades2FeatureKey, value: Bool, completion: ((Bool) -> Void)? = nil) {
        guard featureUnavailableReason(key) == nil else {
            completion?(false)
            return
        }
        // Supported desired settings remain editable while detached.
        let requestID = UUID()
        var completed = false
        send(.setDesired(feature: key.rawValue, value: value), title: "hades2.op.updateFeature",
             completion: { [weak self] success in
                 completed = true
                 if let self, let visible = TrainerDesiredIntents.settle(requestID, in: &self.settings.pendingFeatureIntents[key]) {
                     self.settings[keyPath: key.modelKeyPath] = visible
                 }
                 completion?(success)
             })
        // Like speed, do not stage a request that was synchronously rejected.
        guard !completed else { return }
        let accepted = settings[keyPath: key.modelKeyPath]
        TrainerDesiredIntents.enqueue(value, in: &settings.pendingFeatureIntents[key], acknowledged: accepted, id: requestID)
        settings[keyPath: key.modelKeyPath] = value
    }

    var speedUnavailableReason: TrainerTextToken? {
        if let issue = desiredEditUnavailableReason { return issue }
        guard !exiting else { return presentation("hades2.workbench.unavailable") }
        // Detached edits update only the stored target. A connected game must
        // positively report speed support before any control can change it.
        guard connected else { return nil }
        switch settings.featureSupport["gameSpeed"] {
        case true: return nil
        case false: return presentation("hades2.workbench.unsupported")
        case nil: return presentation("hades2.workbench.unavailable")
        }
    }

    func setGameSpeed(_ text: String) {
        guard let value = Double(text), value.isFinite else { return }
        setGameSpeedValue(value)
    }

    func setGameSpeedValue(_ rawValue: Double, onReply: ((BackendReply) -> Void)? = nil,
                           completion: ((Bool) -> Void)? = nil) {
        guard canEditDesired else {
            completion?(false)
            return
        }
        let value = rawValue
        guard Self.gameSpeedInputRange.contains(value), settings.gameSpeed != value else {
            completion?(false)
            return
        }
        let request = Hades2Request.setDesired(feature: Hades2MultiplierKey.gameSpeed.rawValue, value: value,
                                              includeSpeedReceipt: onReply != nil)
        let intent = Hades2FeatureSettings.PendingGameSpeedIntent(
            requestID: UUID(), value: value,
            requiresTrustedTarget: request.command.requiresTrustedTarget(connected: connected)
        )
        var completed = false
        send(request, title: "hades2.op.updateGameSpeed", interaction: .queuedEdit, announceSuccess: false,
             onReply: onReply, completion: { [weak self] success in
            completed = true
            if let self, let index = self.settings.pendingGameSpeedIntents.firstIndex(where: { $0.requestID == intent.requestID }) {
                self.settings.pendingGameSpeedIntents.remove(at: index)
            }
            completion?(success)
        })
        // A synchronous rejection never entered Core's queue.
        if !completed { settings.pendingGameSpeedIntents.append(intent) }
    }

    func retireTargetBoundSpeedIntents() {
        // Drop optimistic input from the retired owner. Core cancels queued
        // requests; a dispatched reply may still acknowledge the durable value.
        settings.pendingGameSpeedIntents.removeAll(where: \.requiresTrustedTarget)
    }

    func setBoonRarity(target: String, forceLegendary: Bool, forceDuo: Bool, completion: ((Bool) -> Void)? = nil) {
        guard canEditDesired, ["Common", "Rare", "Epic", "Heroic"].contains(target) else {
            completion?(false)
            return
        }
        let requestID = UUID()
        let value = Hades2FeatureSettings.BoonRarityIntent(target: target, forceLegendary: forceLegendary, forceDuo: forceDuo)
        var completed = false
        sendEdit(
            request: .setBoonRarity(target: target, forceLegendary: forceLegendary, forceDuo: forceDuo),
            title: "hades2.op.updateBoonRarity"
        ) { [weak self] success in
            completed = true
            if let self, let visible = TrainerDesiredIntents.settle(requestID, in: &self.settings.pendingBoonRarity) {
                self.settings.boonRarityIntent = visible
            }
            completion?(success)
        }
        guard !completed else { return }
        TrainerDesiredIntents.enqueue(value, in: &settings.pendingBoonRarity, acknowledged: settings.boonRarityIntent, id: requestID)
        settings.boonRarityIntent = value
    }

    func setMultiplier(_ key: String, text: String) {
        guard canEditDesired,
              let feature = Hades2MultiplierKey(rawValue: key),
              feature.runtimeOwner == .resident,
              let value = Double(text),
              value.isFinite,
              feature.range.contains(value) else { return }
        let current: Double
        switch feature {
        case .damageMultiplier: current = settings.damageMultiplier
        case .moneyMultiplier: current = settings.moneyMultiplier
        case .resourceMultiplier: current = settings.resourceMultiplier
        case .gameSpeed: return
        }
        guard current != value else { return }
        // The durable readback is applied by applyDesired. A refused or
        // unconfirmed request must not replace that value in the workbench.
        sendEdit(request: .setDesired(feature: feature.rawValue, value: value), title: "hades2.op.updateMultiplier")
    }
}

private extension Hades2FeatureKey {
    @MainActor
    var modelKeyPath: ReferenceWritableKeyPath<Hades2FeatureSettings, Bool> {
        switch self {
        case .invincibility: return \.invincibility
        case .infiniteHealth: return \.infiniteHealth
        case .infiniteMana: return \.infiniteMana
        case .infiniteMoney: return \.infiniteMoney
        case .infiniteRerolls: return \.infiniteRerolls
        case .instantCastCooldown: return \.instantCastCooldown
        case .hexAlwaysReady: return \.hexAlwaysReady
        case .infiniteAmmo: return \.infiniteAmmo
        case .autoMiniGames: return \.autoMiniGames
        case .boonRarityEnabled: return \.boonRarityEnabled
        case .forceEnableRerolls: return \.forceEnableRerolls
        case .moneyMultiplierEnabled: return \.moneyMultiplierEnabled
        case .resourceMultiplierEnabled: return \.resourceMultiplierEnabled
        }
    }
}
