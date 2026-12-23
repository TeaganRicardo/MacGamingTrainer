import SwiftUI
import TrainerCore

struct Hades2GameModule: TrainerGameModule {
    // Identity/protocol descriptor is generated from module.json. Presentation
    // belongs to the Swift module, not the backend manifest.
    static let presentation = TrainerGamePresentation(
        moduleID: descriptor.id, sidebarIconResource: "SidebarIcon.icns"
    )
    // The backend migrates the legacy root file when it starts.
    static let quitResetSettingsPaths = ["\(descriptor.id)/desired-state.json", "desired-state.json"]
    // The worker settles a lost worker's request from the game's kept mailbox receipt.
    static let recoversLostOutcomes = true

    /// Hades-owned presentation namespace. The Host registers this so it can
    /// resolve Hades model tokens without Core learning any Hades vocabulary.
    static let presentationKeyPrefix = Hades2Presentation.Key.prefix

    static func presentationText(
        key: String,
        arguments: [String],
        language: TrainerPresentationLanguage
    ) -> String {
        Hades2Presentation.shared.string(key, language: language, arguments: arguments)
    }

    static func makeModel(services: TrainerModuleServices) -> Hades2TrainerModel {
        Hades2TrainerModel(services: services)
    }
    static func makeContent(model: Hades2TrainerModel) -> Hades2TrainerView { Hades2TrainerView(model: model) }
    static func workbenchSections(model: Hades2TrainerModel) -> [TrainerWorkbenchSectionItem] {
        Hades2WorkbenchSection.allCases.map { section in
            TrainerWorkbenchSectionItem(
                id: section.id,
                titleKey: section.titleKey,
                icon: section.icon,
                separatedFromPrevious: section == .management
            ) {
                model.showWorkbenchSection(section)
            }
        }
    }
    static func workbenchSearch(model: Hades2TrainerModel) -> TrainerWorkbenchSearchCatalog? {
        TrainerWorkbenchSearchCatalog(
            query: Binding(
                get: { model.workbenchSearch },
                set: { model.workbenchSearch = $0 }
            ),
            placeholderKey: "hades2.workbench.search",
            emptyLabelKey: "hades2.workbench.searchEmpty",
            search: { query, localization in
                Hades2WorkbenchCatalog.matches(query) { key in
                    TrainerPresentationLanguage.allCases.map {
                        localization.string(key, language: $0)
                    }
                }.map { entry in
                    let reason = entry.unavailableReason(model: model, localization: localization)
                    return TrainerWorkbenchSearchCatalog.Result(
                        id: entry.id,
                        title: localization.string(entry.titleKey),
                        detail: localization.string(entry.section.titleKey),
                        icon: entry.icon,
                        sectionID: entry.section.id,
                        isAvailable: reason == nil,
                        canNavigate: true,
                        unavailableReason: reason,
                        onNavigate: {
                            model.showWorkbenchSection(entry.section)
                        }
                    )
                }
            }
        )
    }
    static func makeManagementCatalog(
        model: Hades2TrainerModel,
        localization: TrainerLocalizationStore,
        toolWindows: TrainerToolWindowActions
    ) -> TrainerManagementCatalog? {
        Hades2ManagementCatalog.make(
            model: model,
            localization: localization,
            openSaveEditor: {
                toolWindows.open("hades2-save-editor", localization.string("hades2.saveEditor.title")) {
                    makeSaveEditorWindow(model: model)
                }
            }
        )
    }
    static var managedBackupEditor: (@MainActor (Hades2TrainerModel, TrainerSaveSnapshot) -> TrainerToolWindowContent)? {
        { model, snapshot in
            makeSaveEditorWindow(model: model, snapshotID: snapshot.id)
        }
    }

    @MainActor
    static func makeSaveEditorWindow(model: Hades2TrainerModel, snapshotID: String? = nil) -> TrainerToolWindowContent {
        Hades2SaveEditorView.windowContent(model.makeSaveEditorModel(snapshotID: snapshotID))
    }
}

private extension Hades2WorkbenchEntry {
    @MainActor
    func unavailableReason(model: Hades2TrainerModel, localization: TrainerLocalizationStore) -> String? {
        let genericReason = "hades2.workbench.unavailable"
        func unavailable(_ available: Bool, reason key: String? = nil, admissionIssue: TrainerTextToken? = nil) -> String? {
            guard !available else { return nil }
            if let admissionIssue { return localization.string(admissionIssue) }
            if let key {
                let text = localization.string(key)
                if text != key { return text }
            }
            return localization.string(genericReason)
        }
        // A desired edit refused by Core's admission says why, as its control does.
        func desiredUnavailable(_ available: Bool) -> String? {
            unavailable(available, admissionIssue: model.desiredEditUnavailableReason)
        }

        let speedAvailable = model.canEditDesired && model.settings.featureSupport["gameSpeed"] == true
        if let shortcut {
            if let family = shortcut.gatheringFamily {
                let target = model.rooms.gatheringTargets[family]
                return unavailable(model.canGenerateGathering(family),
                    reason: target?.reason ?? (target == nil ? "hades2.gathering.unavailable.scene" : nil))
            }
            switch shortcut {
            case .decreaseGameSpeed, .increaseGameSpeed:
                return desiredUnavailable(speedAvailable)
            case .matureGarden:
                return unavailable(model.canMatureGarden, reason: "hades2.garden.unavailable")
            case .generateChamberFacility:
                return unavailable(model.canGenerateFacility,
                    reason: model.rooms.selectedFacility?.reason ?? model.rooms.facilityReason)
            case .generateChaosGate:
                let target = model.rooms.chaosGateTarget
                return unavailable(model.canGenerateChaosGate,
                    reason: target?.reason ?? (target == nil ? "hades2.chaosGate.unavailable.scene" : nil))
            case .applyWorldExit:
                return model.selectedWorldExitActionUnavailable.map { localization.string($0) }
            case .applyNextOccurrence:
                return model.occurrenceActionUnavailable.map { localization.string($0) }
            case .spawnOlympian, .spawnPickup:
                let selection = shortcut == .spawnOlympian ? model.boonCatalog.selectedOlympianReward : model.boonCatalog.selectedPickupReward
                return unavailable(model.canSpawnBoon(selection))
            case .spawnSpecial:
                return unavailable(model.canPerformSelectedSpecialReward,
                    reason: model.specialRewardOptions.isEmpty ? "hades2.spawn.noItems" : nil)
            case .openSellTraits:
                return model.openSellTraitsUnavailable.map { localization.string($0) }
            case .disableAll:
                return unavailable(model.canDisableAll)
            default:
                if let feature = shortcut.featureKey {
                    let state = model.featurePresentation(feature, enabled: model.isFeatureEnabled(feature))
                        .trainerControlState(using: .standard, localization: localization)
                    guard model.supportsFeature(feature) else {
                        return unavailable(state.isInteractive, reason: "hades2.workbench.unsupported")
                    }
                    return desiredUnavailable(state.isInteractive)
                }
            }
        }

        if let boonStat {
            return unavailable(model.canEditStat(boonStat.rawValue), reason: boonStat.unavailableKey)
        }
        if titleKey.hasPrefix("hades2.stat."), let stat = titleKey.split(separator: ".").last {
            return unavailable(model.canEditStat(String(stat)))
        }
        if Hades2GatheringFamily.allCases.contains(where: { $0.titleKey == titleKey }) {
            return desiredUnavailable(model.canEditDesired)
        }

        switch titleKey {
        case "hades2.spawn.exactBoons":
            return unavailable(model.canAcquireSelectedExactBoon,
                reason: model.visibleExactBoon == nil ? "hades2.acquisition.chooseReward" : nil)
        case "hades2.shortcut.acquireChaosPair":
            return unavailable(model.canAcquireSelectedChaosPair, reason: "hades2.error.chaosExactUnavailable")
        case "hades2.vital.health": return unavailable(model.canSetVital("health"))
        case "hades2.vital.mana": return unavailable(model.canSetVital("mana"))
        case "hades2.vital.armor": return unavailable(model.canSetVital("armor"))
        case "hades2.vital.runGold":
            return unavailable(
                model.canEditRunGold || (model.canSetResource && (!model.settings.infiniteMoney || model.values.moneyLocked)),
                admissionIssue: model.resourceEditUnavailableReason
            )
        case "hades2.metric.rerolls":
            return unavailable(model.canEditRerolls || (model.canSetRerolls && (!model.settings.infiniteRerolls || model.values.rerollsLocked)))
        case "hades2.metric.spellCharge": return unavailable(model.canEditSpellCharge)
        case "hades2.metric.biomeTime":
            return unavailable(model.canEditBiomeTime || (model.values.biomeTimeLocked && model.canChangeBiomeTimeLock(false)))
        case "hades2.feature.damageMultiplier", "hades2.chaosGate.probability", "hades2.gathering.title":
            return desiredUnavailable(model.canEditDesired)
        case "hades2.rarity.minimum":
            return desiredUnavailable(model.canEditDesired && model.supportsFeature(.boonRarityEnabled))
        case "hades2.gathering.restoreNative":
            let hasOverride = section == .rooms ? model.rooms.chaosGateProbability != nil : !model.rooms.gatheringProbabilities.isEmpty
            return desiredUnavailable(model.canEditDesired && hasOverride)
        case "hades2.feature.forceLegendary", "hades2.feature.forceDuo":
            return desiredUnavailable(model.canEditDesired && model.settings.boonRarityEnabled && model.supportsFeature(.boonRarityEnabled))
        case "hades2.resource.materials":
            return unavailable(model.canUseMaterialEditor && model.materials.resources.contains { $0.id != "Money" },
                               admissionIssue: model.resourceEditUnavailableReason)
        case "hades2.section.elements": return unavailable(model.canSetElements && !model.values.elements.compactMap { $0.count }.isEmpty)
        case "hades2.traits.manager": return unavailable(!model.traits.currentRunTraits.isEmpty, reason: "hades2.traits.empty")
        case "hades2.traits.targetLevel", "hades2.traits.targetRarity":
            let isLevel = titleKey == "hades2.traits.targetLevel"
            guard let trait = model.traits.selectedManagedTrait else {
                return unavailable(false, reason: "hades2.traits.empty")
            }
            let supported = isLevel ? trait.canIncreaseLevel : trait.canSetRarity
            let reason = isLevel ? trait.levelReason : trait.rarityReason
            if !supported, let limitation = Hades2Presentation.traitLimitation(reason, using: localization) {
                return limitation
            }
            return unavailable(model.canMutateTraits && supported)
        case "hades2.traits.remainingUses":
            return unavailable(model.canMutateTraits && model.traits.selectedManagedTrait?.canSetRemainingUses == true,
                reason: "hades2.error.traitDurationUnavailable")
        case "hades2.traits.expireNow":
            return unavailable(model.canMutateTraits && model.traits.selectedManagedTrait?.canExpire == true,
                reason: "hades2.error.traitExpiryUnavailable")
        case "hades2.traits.chaos.advance":
            let trait = model.traits.selectedManagedTrait
            return unavailable(model.canMutateTraits && trait?.canAdvanceLifecycle == true
                && trait?.hasTemporaryContextualControls == false, reason: "hades2.error.chaosLifecycleUnavailable")
        case "hades2.traits.remove":
            return unavailable(model.canMutateTraits && model.traits.selectedManagedTrait?.canRemove == true,
                reason: "hades2.error.traitRemovalUnavailable")
        case "hades2.saveEditor.title", "host.saveManagement", "hades2.manage.profiles", "hades2.manage.diagnostics",
             "host.refreshStatus", "hades2.manage.prepareSigning", "hades2.manage.restoreSigning":
            let canUseBackend = model.backendAvailable && model.protocolCompatible && model.canAcceptManagementActionsFromHost
            switch titleKey {
            case "hades2.saveEditor.title", "host.saveManagement": return unavailable(canUseBackend)
            case "hades2.manage.prepareSigning", "hades2.manage.restoreSigning":
                return unavailable(canUseBackend && !model.busy && !model.connected && model.pid == nil,
                    reason: "hades2.manage.signatureExplanation")
            default: return unavailable(canUseBackend && !model.busy)
            }
        case "host.shortcutSettings": return unavailable(model.canAcceptManagementActionsFromHost)
        default: return nil
        }
    }
}
