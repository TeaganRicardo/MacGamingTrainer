import Foundation
import Observation
import TrainerCore

// Resident generation tokens are opaque. Swift String equality would merge
// canonically equivalent spellings which the worker treats as different owners.
struct Hades2CatalogGeneration: Equatable {
    let rawValue: String

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue.utf8.elementsEqual(rhs.rawValue.utf8)
    }
}

@MainActor
@Observable
final class Hades2BoonCatalog {
    var boons: [BoonOption] = []
    fileprivate var cachedBoonDefinitions: [BoonOption] = []
    @ObservationIgnored fileprivate var observedCatalogGeneration: Hades2CatalogGeneration?
    @ObservationIgnored fileprivate var loadedCatalogGeneration: Hades2CatalogGeneration?
    @ObservationIgnored fileprivate var requestedCatalogGeneration: Hades2CatalogGeneration?
    var selectedOlympianReward = ""
    var selectedPickupReward = ""
    var selectedSpecialReward = ""
    var selectedExactBoon = ""
    var exactBoonSearch = ""
    var selectedChaosBlessing = ""
    var selectedChaosCurse = ""
    /// Session-held exact-acquisition settings; never persisted with desired
    /// natural-offer boon rarity, Preferences or Profiles.
    var acquisitionRarity = "Heroic"
    var acquisitionLevel = "1"
    fileprivate(set) var acquisitionTarget: Hades2AcquisitionTarget = .exact
    fileprivate(set) var acquisitionRarityAdjustment: TrainerOrderedOptionResolution.Adjustment = .none
    fileprivate(set) var acquisitionReviewAction: Hades2TrainerModel.AcquisitionAction?
    fileprivate(set) var nativeRarityOrder: [String] = []
    @ObservationIgnored fileprivate var resolvedAcquisitionSignature: String?
    @ObservationIgnored fileprivate var acquisitionLevelIdentity: String?

    func accepts(_ generation: Hades2CatalogGeneration?) -> Bool {
        observedCatalogGeneration == generation
    }

    func clearGeneration() {
        observedCatalogGeneration = nil
        loadedCatalogGeneration = nil
    }

    func retireLiveCatalog() {
        if !boons.isEmpty { boons = [] }
        observedCatalogGeneration = nil
        loadedCatalogGeneration = nil
        requestedCatalogGeneration = nil
        acquisitionReviewAction = nil
    }

    /// The browser can retain static definitions across a disconnect. A live
    /// submission still requires a matching catalog for the current owner.
    func apply(_ patch: Hades2StatePatch, connected: Bool) {
        if let value = patch.boons, connected {
            cachedBoonDefinitions = value.filter(\.browsableWithoutRuntime)
            if !boons.elementsEqual(value, by: { Self.sameCapabilities($0, $1) }) {
                resolvedAcquisitionSignature = nil
            }
            boons = value
        }
        if let value = patch.nativeRarityOrder {
            if nativeRarityOrder != value { resolvedAcquisitionSignature = nil }
            nativeRarityOrder = value
        }
    }

    private static func sameCapabilities(_ lhs: BoonOption, _ rhs: BoonOption) -> Bool {
        lhs.id == rhs.id && lhs.acquisitionMode == rhs.acquisitionMode
            && lhs.rarities == rhs.rarities && lhs.supportsLevel == rhs.supportsLevel
    }
}

extension Hades2TrainerModel {
    var canSpawnReward: Bool { canSpawnReward(for: .admission) }
    func canSpawnReward(for use: Availability) -> Bool {
        connected && capabilities["spawnReward"] == true && permitsAction(use, repeatable: true) && !exiting
    }
    var canAcquireExactReward: Bool { canAcquireExactReward(for: .admission) }
    func canAcquireExactReward(for use: Availability) -> Bool {
        connected && capabilities["acquireExactReward"] == true && permitsAction(use, repeatable: true) && !exiting
    }
    var canAcquireChaosPair: Bool { canAcquireChaosPair(for: .admission) }
    func canAcquireChaosPair(for use: Availability) -> Bool {
        connected && capabilities["acquireChaosPair"] == true && permitsAction(use) && !exiting
    }
    var canOpenSpecialChoice: Bool { canOpenSpecialChoice(for: .admission) }
    func canOpenSpecialChoice(for use: Availability) -> Bool {
        connected && capabilities["specialChoice"] == true && permitsAction(use) && !exiting
    }
    // A validated snapshot also supplies build definitions for navigation
    // when the runtime owner goes away. All execution uses the live catalog.
    var browsableBoons: [BoonOption] {
        if boonCatalog.boons.isEmpty { return boonCatalog.cachedBoonDefinitions }
        return connected ? boonCatalog.boons : boonCatalog.boons.filter(\.browsableWithoutRuntime)
    }

    var exactBoonOptions: [BoonOption] {
        browsableBoons.filter { $0.group == "exact" }
    }

    func canSpawnBoon(_ id: String, for use: Availability = .admission) -> Bool {
        canSpawnReward(for: use) && boonCatalog.boons.contains { $0.id == id }
    }

    var canAcquireSelectedExactBoon: Bool { canAcquireSelectedExactBoon(for: .admission) }
    func canAcquireSelectedExactBoon(for use: Availability) -> Bool {
        canAcquireExactReward(for: use) && liveExactBoon != nil
    }

    var canAcquireSelectedChaosPair: Bool { canAcquireSelectedChaosPair(for: .admission) }
    func canAcquireSelectedChaosPair(for use: Availability) -> Bool {
        canAcquireChaosPair(for: use) && liveChaosPair != nil
    }

    private var liveExactBoon: BoonOption? { selectedExactBoon(in: boonCatalog.boons) }

    private var liveChaosPair: (blessing: BoonOption, curse: BoonOption)? {
        guard let blessing = boonCatalog.boons.first(where: {
            $0.id == boonCatalog.selectedChaosBlessing && $0.group == "exact"
                && $0.acquisitionMode == "chaosBlessing" && !$0.targetID.isEmpty
        }), let curse = boonCatalog.boons.first(where: {
            $0.id == boonCatalog.selectedChaosCurse && $0.group == "exact"
                && $0.acquisitionMode == "chaosCurse" && !$0.targetID.isEmpty
        }) else { return nil }
        return (blessing, curse)
    }

    var genericExactBoonOptions: [BoonOption] {
        exactBoonOptions.filter(Self.isGenericExactBoon).catalogOrdered()
    }

    var filteredExactBoonOptions: [BoonOption] { exactBoonMatches(in: genericExactBoonOptions) }

    var visibleExactBoon: BoonOption? { selectedExactBoon(in: browsableBoons) }

    private func selectedExactBoon(in catalog: [BoonOption]) -> BoonOption? {
        guard let option = catalog.first(where: {
            $0.id == boonCatalog.selectedExactBoon && $0.group == "exact" && Self.isGenericExactBoon($0)
        }) else { return nil }
        return exactBoonMatches(in: [option]).first
    }

    private static func isGenericExactBoon(_ option: BoonOption) -> Bool {
        option.acquisitionMode != "chaosBlessing" && option.acquisitionMode != "chaosCurse"
    }

    private func exactBoonMatches(in options: [BoonOption]) -> [BoonOption] {
        if boonCatalog.exactBoonSearch.allSatisfy(\.isWhitespace) { return options }
        return TrainerWorkbenchSearch.matches(boonCatalog.exactBoonSearch, entries: options) { option in
            [
                option.name, option.englishName, option.targetID, option.id,
                option.sourceId, option.sourceName, option.sourceEnglishName,
                option.sectionTitle, option.englishSectionTitle, option.category, option.englishCategory,
                option.sourceGroup?.title ?? "", option.sourceGroup?.englishTitle ?? "",
            ]
        }
    }

    var specialRewardOptions: [BoonOption] {
        Self.specialRewards(in: browsableBoons)
    }

    private static func specialRewards(in boons: [BoonOption]) -> [BoonOption] {
        let specials = boons.filter { $0.group == "special" }
        var seenSources = Set<String>()
        var nativeActions: [BoonOption] = []
        // Individual exact traits have moved out of Character Rewards, but the
        // same source rows still carry the authoritative native-choice support
        // bit. Synthesize each source entry once without reintroducing the
        // individual exact targets into the mixed list.
        for option in boons where option.nativeChoice && !option.sourceId.isEmpty {
            guard seenSources.insert(option.sourceId).inserted else { continue }
            nativeActions.append(BoonOption(
                id: "native-choice:\(option.sourceId)",
                name: option.nativeChoiceTitle.isEmpty ? option.sectionTitle : option.nativeChoiceTitle,
                englishName: option.nativeChoiceEnglishTitle.isEmpty ? option.englishSectionTitle : option.nativeChoiceEnglishTitle,
                category: option.category,
                englishCategory: option.englishCategory,
                kind: "native_choice",
                group: "special",
                targetID: "",
                officialName: true,
                sectionTitle: option.sectionTitle,
                englishSectionTitle: option.englishSectionTitle,
                sourceId: option.sourceId,
                sourceName: option.sourceName,
                sourceEnglishName: option.sourceEnglishName,
                nativeChoice: true,
                nativeChoiceTitle: option.nativeChoiceTitle,
                nativeChoiceEnglishTitle: option.nativeChoiceEnglishTitle,
                acquisitionMode: "",
                rarities: [],
                supportsLevel: false,
                sortSection: option.sortSection,
                sortGroup: option.sortGroup,
                sortOrder: Int.min
            ))
        }
        return specials + nativeActions
    }
    private var selectedSpecialBoon: BoonOption? {
        Self.specialRewards(in: boonCatalog.boons).first { $0.id == boonCatalog.selectedSpecialReward }
    }
    var canPerformSelectedSpecialReward: Bool { canPerformSelectedSpecialReward(for: .admission) }
    func canPerformSelectedSpecialReward(for use: Availability) -> Bool {
        guard let option = selectedSpecialBoon else { return false }
        return option.kind == "native_choice" ? canOpenSpecialChoice(for: use) : canSpawnReward(for: use)
    }
    private func requestCatalog(_ generation: Hades2CatalogGeneration) {
        guard boonCatalog.loadedCatalogGeneration != generation, boonCatalog.requestedCatalogGeneration != generation else { return }
        boonCatalog.requestedCatalogGeneration = generation
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard self.connected, self.boonCatalog.observedCatalogGeneration == generation else {
                if self.boonCatalog.requestedCatalogGeneration == generation { self.boonCatalog.requestedCatalogGeneration = nil }
                return
            }
            self.api.request(.catalog(generation: generation.rawValue), operation: "hades2.op.refreshCatalog",
                             announceSuccess: false, completion: { [weak self] _ in
                if self?.boonCatalog.requestedCatalogGeneration == generation { self?.boonCatalog.requestedCatalogGeneration = nil }
            })
        }
    }
    func spawnBoon(_ loot: String) {
        _ = spawnBoon(loot, completion: nil)
    }

    @discardableResult
    func spawnBoon(_ loot: String, completion: ((Bool) -> Void)?) -> Bool {
        guard canSpawnBoon(loot) else { return false }
        send(.spawnReward(loot), title: "hades2.op.spawnReward",
             repeatableSpawn: true, completion: completion)
        return true
    }

    enum AcquisitionAction: Equatable {
        case exact, forceExact, chaos

        var target: Hades2AcquisitionTarget { self == .chaos ? .chaos : .exact }
    }

    enum AcquisitionInvocation: Equatable {
        case button, confirmation
    }

    /// Current row determines the effective acquisition settings, independent
    /// of the durable natural-offer Boon Rarity policy.
    private func acquisitionOption(_ target: Hades2AcquisitionTarget) -> BoonOption? {
        switch target {
        case .exact:
            return visibleExactBoon
        case .chaos:
            return exactBoonOptions.first {
                $0.id == boonCatalog.selectedChaosBlessing && $0.acquisitionMode == "chaosBlessing"
            }
        }
    }

    var acquisitionSupportsLevel: Bool { acquisitionOption(boonCatalog.acquisitionTarget)?.supportsLevel == true }
    var acquisitionAllowsCallerRarity: Bool {
        acquisitionOption(boonCatalog.acquisitionTarget).map { !$0.rarities.isEmpty } ?? false
    }
    var acquisitionRarityOptions: [String] {
        acquisitionOption(boonCatalog.acquisitionTarget)?.rarities ?? []
    }
    var acquisitionTargetDescription: String {
        switch boonCatalog.acquisitionTarget {
        case .exact: return visibleExactBoon?.id ?? ""
        case .chaos: return boonCatalog.selectedChaosBlessing
        }
    }

    /// Resolve shared settings for the selected row before sending a request.
    /// A submit that changes the displayed parameters needs an explicit review.
    @discardableResult
    func activateAcquisition(
        _ target: Hades2AcquisitionTarget,
        reviewAction: AcquisitionAction? = nil
    ) -> Bool {
        let previousTarget = boonCatalog.acquisitionTarget
        let previousOption = acquisitionOption(previousTarget)
        let previousLevel = previousOption?.supportsLevel == true ? acquisitionLevelValue : nil
        let previousRarity = previousOption?.rarities.isEmpty == false ? boonCatalog.acquisitionRarity : nil
        let hadSettings = boonCatalog.acquisitionLevelIdentity != nil
        boonCatalog.acquisitionTarget = target
        guard let option = acquisitionOption(target) else {
            boonCatalog.acquisitionRarityAdjustment = .none
            boonCatalog.acquisitionReviewAction = nil
            boonCatalog.resolvedAcquisitionSignature = nil
            return false
        }
        let signature = [
            target.rawValue, option.id, option.rarities.joined(separator: ","),
            option.supportsLevel ? "level" : "no-level", boonCatalog.nativeRarityOrder.joined(separator: ","),
            target == .chaos ? boonCatalog.selectedChaosCurse : ""
        ].joined(separator: "|")
        // Shared input drafts cannot be carried into a different exact boon.
        // Keep the current draft across unchanged resident status/catalog polls.
        let levelIdentity = target.rawValue + "|" + option.id
        if boonCatalog.acquisitionLevelIdentity != levelIdentity {
            if boonCatalog.acquisitionLevelIdentity != nil { boonCatalog.acquisitionLevel = "1" }
            boonCatalog.acquisitionLevelIdentity = levelIdentity
        }
        let showingAnotherTarget = previousTarget != target || boonCatalog.resolvedAcquisitionSignature != signature
        let resolution = TrainerOrderedOptionReconciler.resolve(
            previous: boonCatalog.acquisitionRarity.isEmpty ? nil : boonCatalog.acquisitionRarity,
            supported: option.rarities,
            preferredOrder: boonCatalog.nativeRarityOrder
        )
        // A game-controlled rarity displays N/A but retains the last user's
        // meaningful choice for when another supported target is selected.
        if let rarity = resolution.option { boonCatalog.acquisitionRarity = rarity }
        boonCatalog.resolvedAcquisitionSignature = signature
        if showingAnotherTarget {
            boonCatalog.acquisitionRarityAdjustment = resolution.adjustment
            let level = option.supportsLevel ? acquisitionLevelValue : nil
            let parametersChanged = previousRarity != resolution.option || previousLevel != level
            if let reviewAction, parametersChanged, hadSettings || resolution.requiresVisibleConfirmation {
                boonCatalog.acquisitionReviewAction = reviewAction
                return false
            }
            boonCatalog.acquisitionReviewAction = nil
        }
        return true
    }

    func selectAcquisitionRarity(_ rarity: String) {
        guard acquisitionRarityOptions.contains(rarity) else { return }
        boonCatalog.acquisitionRarity = rarity
        boonCatalog.acquisitionRarityAdjustment = .none
    }

    var canSubmitAcquisitionSettings: Bool {
        guard let option = acquisitionOption(boonCatalog.acquisitionTarget) else { return false }
        if !option.rarities.isEmpty && !option.rarities.contains(boonCatalog.acquisitionRarity) { return false }
        if option.supportsLevel {
            guard acquisitionLevelValue != nil else { return false }
        }
        return true
    }

    private var acquisitionLevelValue: Int? {
        guard let level = Int(boonCatalog.acquisitionLevel.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1...999_999).contains(level) else { return nil }
        return level
    }

    private func acquisitionParameters(for option: BoonOption) -> Hades2Acquisition? {
        if !option.rarities.isEmpty && !option.rarities.contains(boonCatalog.acquisitionRarity) { return nil }
        let level: Int
        if option.supportsLevel {
            guard let value = acquisitionLevelValue else { return nil }
            level = value
        } else {
            level = 1
        }
        return Hades2Acquisition(rarity: option.rarities.isEmpty ? nil : boonCatalog.acquisitionRarity, level: level)
    }

    private enum AcquisitionResolution {
        case ready(Hades2Acquisition)
        case reviewPending
        case invalid
    }

    private enum AcquisitionSubmitOutcome {
        case dispatched
        case reviewPending
        case rejected
    }

    private func reviewedAcquisition(
        for option: BoonOption, action: AcquisitionAction, invocation: AcquisitionInvocation
    ) -> AcquisitionResolution {
        if !activateAcquisition(action.target, reviewAction: action) {
            guard boonCatalog.acquisitionReviewAction == action,
                  acquisitionParameters(for: option) != nil else {
                boonCatalog.acquisitionReviewAction = nil
                return .invalid
            }
            return .reviewPending
        }
        if let review = boonCatalog.acquisitionReviewAction {
            if review != action {
                guard invocation != .confirmation,
                      acquisitionParameters(for: option) != nil else { return .invalid }
                boonCatalog.acquisitionReviewAction = action
                return .reviewPending
            }
            if invocation != .confirmation {
                return acquisitionParameters(for: option) == nil ? .invalid : .reviewPending
            }
        }
        guard let parameters = acquisitionParameters(for: option) else { return .invalid }
        boonCatalog.acquisitionReviewAction = nil
        return .ready(parameters)
    }

    @discardableResult
    func acquireExactBoon(
        _ reward: String, force: Bool = false, invocation: AcquisitionInvocation = .button,
        completion: ((Bool) -> Void)? = nil
    ) -> Bool {
        acquireExactBoonResult(
            reward, force: force, invocation: invocation, completion: completion
        ) == .dispatched
    }

    private func acquireExactBoonResult(
        _ reward: String, force: Bool, invocation: AcquisitionInvocation, completion: ((Bool) -> Void)?
    ) -> AcquisitionSubmitOutcome {
        guard canAcquireExactReward,
              let option = liveExactBoon, option.id == reward,
              !force || option.supportsForceAcquisition
            else { return .rejected }
        switch reviewedAcquisition(
            for: option, action: force ? .forceExact : .exact, invocation: invocation
        ) {
        case .ready(let acquisition):
            send(
                .acquireExactBoon(
                    reward: reward,
                    rarity: acquisition.rarity,
                    level: option.supportsLevel ? acquisition.level : nil,
                    force: force
                ),
                title: force ? "hades2.spawn.forceEquipment" : "hades2.op.acquireSelectedReward",
                repeatableSpawn: true,
                completion: completion
            )
            return .dispatched
        case .reviewPending:
            presentFeedback(presentation("hades2.acquisition.reviewChanged"), tone: .warning)
            return .reviewPending
        case .invalid:
            return .rejected
        }
    }

    @discardableResult
    func acquireChaosPair(
        blessingReward: String,
        curseReward: String,
        invocation: AcquisitionInvocation = .button,
        completion: ((Bool) -> Void)? = nil
    ) -> Bool {
        acquireChaosPairResult(
            blessingReward: blessingReward,
            curseReward: curseReward,
            invocation: invocation,
            completion: completion
        ) == .dispatched
    }

    private func acquireChaosPairResult(
        blessingReward: String,
        curseReward: String,
        invocation: AcquisitionInvocation,
        completion: ((Bool) -> Void)?
    ) -> AcquisitionSubmitOutcome {
        guard canAcquireChaosPair, blessingReward == boonCatalog.selectedChaosBlessing, curseReward == boonCatalog.selectedChaosCurse,
              let (blessing, curse) = liveChaosPair else { return .rejected }
        switch reviewedAcquisition(for: blessing, action: .chaos, invocation: invocation) {
        case .ready(let acquisition):
            send(
                .acquireChaosPair(
                    blessing: blessing.targetID,
                    curse: curse.targetID,
                    rarity: acquisition.rarity,
                    level: blessing.supportsLevel ? acquisition.level : nil
                ),
                title: "hades2.op.acquireChaosPair",
                completion: completion
            )
            return .dispatched
        case .reviewPending:
            presentFeedback(presentation("hades2.acquisition.reviewChanged"), tone: .warning)
            return .reviewPending
        case .invalid:
            return .rejected
        }
    }

    func performSpecialReward(_ reward: String) {
        _ = performSpecialReward(reward, completion: nil)
    }

    @discardableResult
    func performSpecialReward(_ reward: String, completion: ((Bool) -> Void)?) -> Bool {
        guard let option = Self.specialRewards(in: boonCatalog.boons).first(where: { $0.id == reward }) else { return false }
        if option.kind == "native_choice" {
            // Native modal presentation remains exclusive, unlike repeatable drops.
            guard canOpenSpecialChoice, !option.sourceId.isEmpty else { return false }
            send(
                .openSpecialChoice(source: option.sourceId),
                title: "hades2.receipt.openChoice",
                titleArguments: [option.nativeChoiceTitle.isEmpty
                    ? "hades2.spawn.rewardChoice"
                    : option.nativeChoiceTitle],
                announceSuccess: false,
                // Match Sell Boons: typed receipts own the eventual outcome.
                // Transport acceptance may reject immediately, but it cannot
                // play the same completed sound as a confirmed drop.
                completion: completion.map { report in { accepted in
                    if !accepted { report(false) }
                } }
            )
            return true
        }
        return spawnBoon(option.id, completion: completion)
    }

    func observeCatalogGeneration(_ generation: Hades2CatalogGeneration?, isCatalog: Bool, reportsGeneration: Bool) {
        if isCatalog {
            boonCatalog.loadedCatalogGeneration = generation
        } else if reportsGeneration {
            if !boonCatalog.accepts(generation) {
                boonCatalog.retireLiveCatalog()
            }
            boonCatalog.observedCatalogGeneration = connected ? generation : nil
            if let generation = boonCatalog.observedCatalogGeneration { requestCatalog(generation) }
        }
    }
}
