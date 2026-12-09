import Foundation
import TrainerCore

extension HadesFeature {
    var icon: String { cheatDefinition.icon }
}

extension HadesShortcutAction {
    var icon: String {
        if let definition = HadesCheatCatalog.definition(id: rawValue) {
            return definition.icon
        }
        return switch self {
        case .decreaseGameSpeed, .increaseGameSpeed: TrainerSemanticIcon.Concept.timeScale
        case .applyWorldExit: HadesWorkbenchIcon.doorway
        case .applyWorldOccurrence: HadesWorkbenchIcon.characterReward
        case .generateChamberObject: HadesWorkbenchIcon.chamberObject
        case .spawnOlympian: TrainerSemanticIcon.Section.effects
        case .spawnPickup: TrainerSemanticIcon.Section.inventory
        case .spawnSpecial: HadesWorkbenchIcon.characterReward
        case .acquireChaosPair: HadesWorkbenchIcon.portal
        case .acquireExactBoon: TrainerSemanticIcon.Action.acquire
        case .openSellTraits: HadesWorkbenchIcon.purge
        default: TrainerSemanticIcon.Concept.controls
        }
    }
}

/// The visible workbench and shortcut registry follow the shared product order.
enum HadesWorkbenchSection: String, CaseIterable, Identifiable {
    case values, common, boons, resources, rooms, management

    var id: String { "hades-workbench-\(rawValue)" }
    var titleKey: String {
        switch self {
        case .values: "hades.section.runData"
        case .common: "hades.section.common"
        case .boons: "hades.section.boonsAndEffects"
        case .resources: "hades.section.resourcesAndGathering"
        case .rooms: "hades.section.roomsAndRewards"
        case .management: "hades.management"
        }
    }
    var icon: String {
        switch self {
        case .values: TrainerSemanticIcon.Section.metrics
        case .common: TrainerSemanticIcon.Section.general
        case .boons: TrainerSemanticIcon.Section.effects
        case .resources: TrainerSemanticIcon.Section.inventory
        case .rooms: TrainerSemanticIcon.Section.navigation
        case .management: TrainerSemanticIcon.Section.settings
        }
    }

    static var visible: [Self] { allCases }
}

enum HadesWorkbenchIcon {
    static let godGauge = HadesCheatIcon.godGauge
    static let purge = HadesCheatIcon.purge
    static let catalog = TrainerSemanticIcon.Concept.precision
    static let level = TrainerSemanticIcon.Concept.level
    static let route = "arrow.triangle.branch"
    static let chamberObject = "shippingbox"
    static let fishing = HadesCheatIcon.fishing
    static let portal = HadesCheatIcon.portal
    static let characterReward = "moon.stars.fill"
    static let doorway = TrainerSemanticIcon.Section.navigation
    static let refreshStatus = TrainerSemanticIcon.Tool.refreshStatus

    static func worldObject(for id: String) -> String {
        switch id.replacingOccurrences(of: "world.", with: "") {
        case "trove": return "shippingbox.fill"
        case "well": return "drop.circle.fill"
        case "purge": return "arrow.left.arrow.right.circle"
        case "fishing": return fishing
        case "chaos", "chaosGate": return portal
        default: return chamberObject
        }
    }

    static func icon(for titleKey: String) -> String? {
        switch titleKey {
        case "hades.health", "hades.maxHealth": return TrainerSemanticIcon.Concept.vitality
        case "hades.money": return TrainerSemanticIcon.Concept.currency
        case "hades.rerolls": return TrainerSemanticIcon.Concept.randomize
        case "hades.godGauge": return godGauge
        case "hades.gameSpeed": return TrainerSemanticIcon.Concept.timeScale
        case "hades.currentTraits": return TrainerSemanticIcon.Concept.controls
        case "hades.catalog", "hades.exactSource", "hades.selectTrait": return catalog
        case "hades.rarity", "hades.minimumRarity", "hades.setRarity": return TrainerSemanticIcon.Concept.quality
        case "hades.rarity.forceLegendary": return HadesCheatIcon.legendary
        case "hades.rarity.forceDuo": return HadesCheatIcon.duo
        case "hades.level", "hades.setLevel": return level
        case "hades.apply": return TrainerSemanticIcon.Action.apply
        case "hades.remove", "hades.cancelCurse": return TrainerSemanticIcon.Action.remove
        case "hades.purgingPool": return purge
        case "hades.chaosPair": return portal
        case "hades.chaosBlessing", "hades.chaosCurse": return TrainerSemanticIcon.Section.effects
        case "hades.remainingUses", "hades.expireEffect": return TrainerSemanticIcon.Concept.duration
        case "hades.activateBlessing": return TrainerSemanticIcon.Concept.actionSpeed
        case "hades.refreshEffect": return TrainerSemanticIcon.Concept.refresh
        case "hades.resources": return TrainerSemanticIcon.Section.inventory
        case "hades.gainResource": return TrainerSemanticIcon.Action.acquire
        case "hades.fishing.probability": return fishing
        case "hades.chaosGate.probability": return portal
        case "hades.spawn.olympianBoons": return TrainerSemanticIcon.Section.effects
        case "hades.spawn.pickupRewards": return TrainerSemanticIcon.Section.inventory
        case "hades.spawn.characterRewards": return characterReward
        case "hades.worldActions.modifyExit": return doorway
        case "hades.occurrence.title": return characterReward
        case "hades.chamberObject": return chamberObject
        case "host.refreshStatus": return refreshStatus
        case "hades.saveEditor.title": return TrainerSemanticIcon.Tool.saveEditor
        case "host.saveManagement": return TrainerSemanticIcon.Tool.saveManagement
        case "host.shortcutSettings": return TrainerSemanticIcon.Tool.shortcuts
        case "hades.manage.profiles": return TrainerSemanticIcon.Tool.profiles
        case "hades.manage.diagnostics": return TrainerSemanticIcon.Tool.diagnostics
        case "host.viewLog": return TrainerSemanticIcon.Tool.log
        case "host.viewLogHistory": return TrainerSemanticIcon.Tool.logHistory
        case "host.clearCompletedLogs": return TrainerSemanticIcon.Tool.clearLogs
        default: return nil
        }
    }
}

struct HadesWorkbenchEntry: Identifiable {
    let id: String
    let titleKey: String
    let section: HadesWorkbenchSection
    var shortcut: HadesShortcutAction? = nil
    var resource: HadesResourceDefinition? = nil
    var worldNames: [String: String]? = nil

    var requiresExpandedMetrics: Bool { id.hasPrefix("numeric.") }

    @MainActor
    func unavailableReason(model: HadesTrainerModel) -> TrainerTextToken? {
        if let shortcut { return model.shortcutUnavailableReason(shortcut) }
        if requiresExpandedMetrics { return model.intentUnavailableReason }
        if resource != nil { return model.resourceEditorUnavailableReason }

        switch id {
        case "hades.health", "hades.maxHealth", "hades.money", "hades.rerolls", "hades.godGauge",
             "hades.gainResource":
            return model.liveEditUnavailableReason
        case "hades.gameSpeed", "hades.minimumRarity", "hades.fishing.probability", "hades.chaosGate.probability":
            return model.intentUnavailableReason
        case "hades.rarity.forceLegendary", "hades.rarity.forceDuo":
            return model.forcedRarityUnavailableReason
        case "hades.purgingPool":
            return model.shortcutUnavailableReason(.openSellTraits)
        case "hades.chaosPair":
            return model.shortcutUnavailableReason(.acquireChaosPair)
        case "hades.setLevel", "hades.setRarity", "hades.remove", "hades.remainingUses", "hades.apply",
             "hades.activateBlessing", "hades.expireEffect", "hades.refreshEffect":
            return model.traitActionUnavailableReason
        case "hades.resources":
            return model.resourceEditorUnavailableReason
        case "hades.spawn.olympianBoons":
            return model.rewardActionUnavailableReason(.olympian)
        case "hades.spawn.pickupRewards":
            return model.rewardActionUnavailableReason(.pickup)
        case "hades.spawn.characterRewards":
            return model.rewardActionUnavailableReason(.special)
        case "world.fishing":
            return model.shortcutUnavailableReason(.generateFishing)
        case "world.trove", "world.well", "world.purge":
            return model.chamberObjectUnavailableReason(String(id.dropFirst("world.".count)))
        case "host.refreshStatus", "hades.manage.profiles", "hades.manage.diagnostics":
            return model.hostActionsEnabled ? nil : HadesTrainerModel.workbenchUnavailable
        case "hades.saveEditor.title", "host.saveManagement":
            return model.canUseBackend ? nil : HadesTrainerModel.workbenchUnavailable
        default:
            // Catalog pickers, locally scoped selections and other read-only
            // navigation still have a usable destination without a game lease.
            return nil
        }
    }
    var icon: String {
        if let shortcut { return shortcut.icon }
        if let resource { return HadesResourceIcon.systemName(for: resource.id) }
        if worldNames != nil { return HadesWorkbenchIcon.worldObject(for: id) }
        if let feature = HadesFeature.allCases.first(where: { $0.key == titleKey }) {
            return feature.icon
        }
        if let icon = HadesWorkbenchIcon.icon(for: titleKey) { return icon }
        return section.icon
    }

}
enum HadesWorkbenchCatalog {
    /// Single visible-order owner for shortcut defaults and the settings list.
    static let orderedShortcutActions: [HadesShortcutAction] = [
        .invincibility,
        .infiniteHealth,
        .infiniteMoney,
        .infiniteRerolls,
        .fullGodGauge,
        .infiniteAmmo,
        .forceEnableRerolls,
        .decreaseGameSpeed,
        .increaseGameSpeed,
        .boonRarityEnabled,
        .openSellTraits,
        .acquireChaosPair,
        .acquireExactBoon,
        .moneyMultiplierEnabled,
        .resourceMultiplierEnabled,
        .generateFishing,
        .applyWorldExit,
        .applyWorldOccurrence,
        .generateChamberObject,
        .generateChaosGate,
        .spawnOlympian,
        .spawnPickup,
        .spawnSpecial,
        .disableAll,
    ]

    static func shortcutActions(in section: HadesWorkbenchSection) -> [HadesShortcutAction] {
        orderedShortcutActions.filter { self.section(for: $0) == section }
    }

    private static func section(for action: HadesShortcutAction) -> HadesWorkbenchSection {
        switch action {
        case .boonRarityEnabled, .openSellTraits, .acquireChaosPair, .acquireExactBoon: .boons
        case .moneyMultiplierEnabled, .resourceMultiplierEnabled, .generateFishing: .resources
        case .applyWorldExit, .applyWorldOccurrence, .generateChamberObject,
             .generateChaosGate, .spawnOlympian, .spawnPickup, .spawnSpecial: .rooms
        case .disableAll: .management
        default: .common
        }
    }

    static let entries: [HadesWorkbenchEntry] = {
        let actions = orderedShortcutActions.map { action in
            HadesWorkbenchEntry(
                id: "shortcut.\(action.rawValue)",
                titleKey: action.key,
                section: section(for: action),
                shortcut: action
            )
        }
        let other: [(HadesWorkbenchSection, [String])] = [
            (.values, ["hades.health", "hades.maxHealth", "hades.money", "hades.rerolls",
                       "hades.godGauge"]),
            (.common, ["hades.gameSpeed"]),
            (.boons, ["hades.rarity.forceLegendary", "hades.rarity.forceDuo",
                      "hades.currentTraits", "hades.purgingPool", "hades.catalog", "hades.exactSource", "hades.selectTrait",
                      "hades.rarity", "hades.minimumRarity",
                      "hades.level", "hades.setLevel", "hades.setRarity", "hades.apply", "hades.remove", "hades.chaosPair",
                      "hades.chaosBlessing", "hades.chaosCurse",
                      "hades.remainingUses", "hades.activateBlessing", "hades.expireEffect", "hades.refreshEffect"]),
            (.resources, ["hades.resources", "hades.gainResource", "hades.fishing.probability"]),
            (.rooms, ["hades.chaosGate.probability", "hades.spawn.olympianBoons", "hades.spawn.pickupRewards", "hades.spawn.characterRewards"]),
            (.management, ["host.refreshStatus", "hades.saveEditor.title", "host.saveManagement", "host.shortcutSettings",
                           "hades.manage.profiles", "hades.manage.diagnostics", "host.viewLog",
                           "host.viewLogHistory", "host.clearCompletedLogs"]),
        ]
        let fixed = other.flatMap { section, keys in
            keys.map { HadesWorkbenchEntry(id: $0, titleKey: $0, section: section) }
        }
        let numbers = HadesFeature.allCases.filter {
            !$0.isToggle && $0 != .gameSpeed && $0 != .moneyMultiplier && $0 != .resourceMultiplier
        }.map {
            HadesWorkbenchEntry(id: "numeric.\($0.rawValue)", titleKey: $0.key, section: .values)
        }
        return actions + fixed + numbers
    }()

    static func matches(
        _ query: String,
        resources: [HadesResourceDefinition],
        worldTerms: [String: [String: String]] = [:],
        resolving labels: (String) -> [String]
    ) -> [HadesWorkbenchEntry] {
        let dynamic = resources.map {
            HadesWorkbenchEntry(id: "resource.\($0.id)", titleKey: "hades.resources",
                                section: .resources, resource: $0)
        }
        let world = worldTerms.sorted { $0.key < $1.key }.map { key, names in
            HadesWorkbenchEntry(id: "world.\(key)", titleKey: "hades.chamberObject",
                section: key == "fishing" ? .resources : .rooms, worldNames: names)
        }
        return TrainerWorkbenchSearch.matches(query, entries: entries + dynamic + world) { entry in
            labels(entry.titleKey) + labels(entry.section.titleKey)
                + (entry.resource.map { Array($0.names.values) + [$0.id] } ?? [])
                + (entry.worldNames.map { Array($0.values) } ?? [])
        }
    }
}
