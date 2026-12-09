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
        let editor = model.makeSaveEditorModel(snapshotID: snapshotID)
        return TrainerToolWindowContent(canClose: { !editor.busy }, onClose: editor.close) {
            Hades2SaveEditorView(model: editor)
        }
    }
}

private extension Hades2WorkbenchEntry {
    @MainActor
    func unavailableReason(model: Hades2TrainerModel, localization: TrainerLocalizationStore) -> String? {
        let genericReason = "hades2.workbench.unavailable"
        func unavailable(_ available: Bool, reason key: String? = nil) -> String? {
            guard !available else { return nil }
            if let key {
                let text = localization.string(key)
                if text != key { return text }
            }
            return localization.string(genericReason)
        }

        let speedAvailable = model.canEditDesired && model.featureSupport["gameSpeed"] == true
        if let shortcut {
            if let family = shortcut.gatheringFamily {
                let target = model.gatheringTargets[family]
                return unavailable(model.canGenerateGathering(family),
                    reason: target?.reason ?? (target == nil ? "hades2.gathering.unavailable.scene" : nil))
            }
            switch shortcut {
            case .decreaseGameSpeed, .increaseGameSpeed:
                return unavailable(speedAvailable)
            case .matureGarden:
                return unavailable(model.canMatureGarden, reason: "hades2.garden.unavailable")
            case .generateChamberFacility:
                return unavailable(model.canGenerateFacility,
                    reason: model.selectedFacility?.reason ?? model.facilityReason)
            case .generateChaosGate:
                let target = model.chaosGateTarget
                return unavailable(model.canGenerateChaosGate,
                    reason: target?.reason ?? (target == nil ? "hades2.chaosGate.unavailable.scene" : nil))
            case .applyWorldExit:
                return unavailable(model.canSelectWorldExit, reason: "hades2.worldActions.noExit")
            case .applyNextOccurrence:
                return unavailable(model.canSelectWorldOccurrenceTarget || model.occurrenceActionAvailable,
                    reason: "hades2.error.worldActionUnavailable")
            case .spawnOlympian, .spawnPickup:
                let group = shortcut == .spawnOlympian ? "olympian" : "pickup"
                return unavailable(model.canSpawnReward && model.boons.contains { $0.group == group })
            case .spawnSpecial:
                return unavailable(model.canPerformSelectedSpecialReward,
                    reason: model.specialRewardOptions.isEmpty ? "hades2.spawn.noItems" : nil)
            case .acquireExactBoon:
                return unavailable(model.canAcquireExactReward && model.visibleExactBoon != nil,
                    reason: model.visibleExactBoon == nil ? "hades2.acquisition.chooseReward" : nil)
            case .acquireChaosPair:
                return unavailable(model.canAcquireChaosPair
                    && model.exactBoonOptions.contains { $0.id == model.selectedChaosBlessing && $0.acquisitionMode == "chaosBlessing" }
                    && model.exactBoonOptions.contains { $0.id == model.selectedChaosCurse && $0.acquisitionMode == "chaosCurse" },
                    reason: "hades2.error.chaosExactUnavailable")
            case .openSellTraits:
                return unavailable(model.canOpenSellTraits, reason: "hades2.error.sellNeedsTraitOwner")
            case .disableAll:
                return unavailable(model.canDisableAll)
            default:
                if let feature = shortcut.featureKey {
                    let state = model.featurePresentation(feature, enabled: model.isFeatureEnabled(feature))
                        .trainerControlState(using: .standard, localization: localization)
                    return unavailable(state.isInteractive,
                        reason: model.supportsFeature(feature) ? nil : "hades2.workbench.unsupported")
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
            return unavailable(model.canEditDesired)
        }

        switch titleKey {
        case "hades2.vital.health": return unavailable(model.canSetVital("health"))
        case "hades2.vital.mana": return unavailable(model.canSetVital("mana"))
        case "hades2.vital.armor": return unavailable(model.canSetVital("armor"))
        case "hades2.vital.runGold":
            return unavailable(model.canEditRunGold || (model.canSetResource && (!model.infiniteMoney || model.moneyLocked)))
        case "hades2.metric.rerolls":
            return unavailable(model.canEditRerolls || (model.canSetRerolls && (!model.infiniteRerolls || model.rerollsLocked)))
        case "hades2.metric.spellCharge": return unavailable(model.canEditSpellCharge)
        case "hades2.metric.biomeTime":
            return unavailable(model.canEditBiomeTime || (model.biomeTimeLocked && model.canChangeBiomeTimeLock(false)))
        case "hades2.feature.damageMultiplier", "hades2.chaosGate.probability", "hades2.gathering.title":
            return unavailable(model.canEditDesired)
        case "hades2.rarity.minimum":
            return unavailable(model.canEditDesired && model.supportsFeature(.boonRarityEnabled))
        case "hades2.gathering.restoreNative":
            let hasOverride = section == .rooms ? model.chaosGateProbability != nil : !model.gatheringProbabilities.isEmpty
            return unavailable(model.canEditDesired && hasOverride)
        case "hades2.feature.forceLegendary", "hades2.feature.forceDuo":
            return unavailable(model.canEditDesired && model.boonRarityEnabled && model.supportsFeature(.boonRarityEnabled))
        case "hades2.resource.materials":
            return unavailable(model.canUseMaterialEditor && model.resources.contains { $0.id != "Money" })
        case "hades2.section.elements": return unavailable(model.canSetElements && !model.elements.compactMap { $0.count }.isEmpty)
        case "hades2.traits.manager": return unavailable(!model.currentRunTraits.isEmpty, reason: "hades2.traits.empty")
        case "hades2.traits.targetLevel", "hades2.traits.targetRarity":
            let isLevel = titleKey == "hades2.traits.targetLevel"
            guard let trait = model.selectedManagedTrait else {
                return unavailable(false, reason: "hades2.traits.empty")
            }
            let supported = isLevel ? trait.canIncreaseLevel : trait.canSetRarity
            let reason = isLevel ? trait.levelReason : trait.rarityReason
            if !supported, let limitation = Hades2Presentation.traitLimitation(reason, using: localization) {
                return limitation
            }
            return unavailable(model.canMutateTraits && supported)
        case "hades2.traits.remainingUses":
            return unavailable(model.canMutateTraits && model.selectedManagedTrait?.canSetRemainingUses == true,
                reason: "hades2.error.traitDurationUnavailable")
        case "hades2.traits.expireNow":
            return unavailable(model.canMutateTraits && model.selectedManagedTrait?.canExpire == true,
                reason: "hades2.error.traitExpiryUnavailable")
        case "hades2.traits.chaos.advance":
            let trait = model.selectedManagedTrait
            return unavailable(model.canMutateTraits && trait?.canAdvanceLifecycle == true
                && trait?.hasTemporaryContextualControls == false, reason: "hades2.error.chaosLifecycleUnavailable")
        case "hades2.traits.remove":
            return unavailable(model.canMutateTraits && model.selectedManagedTrait?.canRemove == true,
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
