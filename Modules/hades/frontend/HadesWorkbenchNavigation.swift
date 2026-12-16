import Foundation
import TrainerCore

extension HadesFeature {
    var icon: TrainerSemanticIcon { cheatDefinition.icon }
}

extension HadesShortcutAction {
    var icon: TrainerSemanticIcon {
        switch self {
        case .decreaseGameSpeed, .increaseGameSpeed: HadesCheatCatalog.definition(id: "gameSpeed")!.icon
        case .applyWorldExit: .exit
        case .applyWorldOccurrence: .walk
        case .generateChamberObject: .pavilion
        case .spawnOlympian: HadesCheatCatalog.definition(id: "spawnReward")!.icon
        case .spawnPickup: .dropCrystal
        case .spawnSpecial: .person
        default: HadesCheatCatalog.definition(id: rawValue)!.icon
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
    var icon: TrainerSemanticIcon {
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

private func worldIcon(for id: String) -> TrainerSemanticIcon {
    switch id {
    case "trove": .chest
    case "well": .drop
    case "purge": HadesShortcutAction.openSellTraits.icon
    case "fishing": HadesShortcutAction.generateFishing.icon
    case "chaos", "chaosGate": HadesShortcutAction.generateChaosGate.icon
    default: HadesShortcutAction.generateChamberObject.icon
    }
}

struct HadesWorkbenchEntry: Identifiable {
    let id: String
    let titleKey: String
    let section: HadesWorkbenchSection
    let icon: TrainerSemanticIcon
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
        case "hades.chaosPair", "hades.shortcut.acquireChaosPair":
            return model.acquisitionUnavailableReason(.chaos)
        case "hades.shortcut.acquireExactBoon":
            return model.acquisitionUnavailableReason(.exact)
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
        .autoFishing,
        .freezeTightDeadline,
        .decreaseGameSpeed,
        .increaseGameSpeed,
        .boonRarityEnabled,
        .openSellTraits,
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
        case .boonRarityEnabled, .openSellTraits: .boons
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
                icon: action.icon,
                shortcut: action
            )
        }
        let other: [(HadesWorkbenchSection, [(String, TrainerSemanticIcon)])] = [
            (.values, [
                ("hades.health", HadesCheatCatalog.definition(id: "health")!.icon),
                ("hades.maxHealth", HadesCheatCatalog.definition(id: "maxHealth")!.icon),
                ("hades.money", HadesCheatCatalog.definition(id: "money")!.icon),
                ("hades.rerolls", HadesCheatCatalog.definition(id: "rerolls")!.icon),
                ("hades.godGauge", HadesCheatCatalog.definition(id: "godGauge")!.icon),
            ]),
            (.common, [
                ("hades.gameSpeed", HadesCheatCatalog.definition(id: "gameSpeed")!.icon),
            ]),
            (.boons, [
                ("hades.rarity.forceLegendary", HadesCheatCatalog.definition(id: "forceLegendary")!.icon),
                ("hades.rarity.forceDuo", HadesCheatCatalog.definition(id: "forceDuo")!.icon),
                ("hades.currentTraits", .controls),
                ("hades.catalog", .focus),
                ("hades.exactSource", .focus),
                ("hades.selectTrait", .focus),
                ("hades.shortcut.acquireExactBoon", .focus),
                ("hades.shortcut.acquireChaosPair", .splitCircle),
                ("hades.purgingPool", HadesCheatCatalog.definition(id: "openSellTraits")!.icon),
                ("hades.rarity", HadesCheatCatalog.definition(id: "boonRarityEnabled")!.icon),
                ("hades.minimumRarity", HadesCheatCatalog.definition(id: "boonRarityEnabled")!.icon),
                ("hades.level", .level),
                ("hades.setLevel", .level),
                ("hades.setRarity", HadesCheatCatalog.definition(id: "boonRarityEnabled")!.icon),
                ("hades.apply", .success),
                ("hades.remove", .trash),
                ("hades.chaosPair", .splitCircle),
                ("hades.chaosBlessing", .spark),
                ("hades.chaosCurse", .mask),
                ("hades.remainingUses", .hourglass),
                ("hades.activateBlessing", .bolt),
                ("hades.expireEffect", .hourglass),
                ("hades.refreshEffect", .refresh),
            ]),
            (.resources, [
                ("hades.resources", .crystal),
                ("hades.gainResource", HadesCheatCatalog.definition(id: "gainResource")!.icon),
                ("hades.fishing.probability", HadesShortcutAction.generateFishing.icon),
            ]),
            (.rooms, [
                ("hades.chaosGate.probability", HadesShortcutAction.generateChaosGate.icon),
                ("hades.spawn.olympianBoons", HadesShortcutAction.spawnOlympian.icon),
                ("hades.spawn.pickupRewards", HadesShortcutAction.spawnPickup.icon),
                ("hades.spawn.characterRewards", HadesShortcutAction.spawnSpecial.icon),
            ]),
            (.management, [
                ("host.refreshStatus", TrainerSemanticIcon.Tool.refreshStatus),
                ("hades.saveEditor.title", TrainerSemanticIcon.Tool.saveEditor),
                ("host.saveManagement", TrainerSemanticIcon.Tool.saveManagement),
                ("host.shortcutSettings", TrainerSemanticIcon.Tool.shortcuts),
                ("hades.manage.profiles", TrainerSemanticIcon.Tool.profiles),
                ("hades.manage.diagnostics", TrainerSemanticIcon.Tool.diagnostics),
                ("host.viewLog", TrainerSemanticIcon.Tool.log),
                ("host.viewLogHistory", TrainerSemanticIcon.Tool.logHistory),
                ("host.clearCompletedLogs", TrainerSemanticIcon.Tool.clearLogs),
            ]),
        ]
        let fixed = other.flatMap { section, entries in
            entries.map { HadesWorkbenchEntry(id: $0.0, titleKey: $0.0, section: section, icon: $0.1) }
        }
        let numbers = HadesFeature.allCases.filter {
            !$0.isToggle && $0 != .gameSpeed && $0 != .moneyMultiplier && $0 != .resourceMultiplier
        }.map {
            HadesWorkbenchEntry(id: "numeric.\($0.rawValue)", titleKey: $0.key, section: .values, icon: $0.icon)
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
                                section: .resources, icon: HadesResourceIcon.icon(for: $0.id), resource: $0)
        }
        let world = worldTerms.sorted { $0.key < $1.key }.map { key, names in
            HadesWorkbenchEntry(id: "world.\(key)", titleKey: "hades.chamberObject",
                section: key == "fishing" ? .resources : .rooms, icon: worldIcon(for: key), worldNames: names)
        }
        return TrainerWorkbenchSearch.matches(query, entries: entries + dynamic + world) { entry in
            labels(entry.titleKey) + labels(entry.section.titleKey)
                + (entry.resource.map { Array($0.names.values) + [$0.id] } ?? [])
                + (entry.worldNames.map { Array($0.values) } ?? [])
        }
    }
}
