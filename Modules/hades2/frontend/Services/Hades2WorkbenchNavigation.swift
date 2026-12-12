import Foundation
import TrainerCore

extension Hades2GatheringFamily {
    var icon: TrainerSemanticIcon { shortcutAction.icon }
}

extension ShortcutAction {
    var icon: TrainerSemanticIcon {
        let id: String = switch self {
        case .decreaseGameSpeed, .increaseGameSpeed: "gameSpeed"
        case .spawnOlympian: "spawnReward"
        default: rawValue
        }
        return Hades2CheatCatalog.definition(id: id)!.icon
    }

    var commonFeatureIcon: TrainerSemanticIcon? {
        Hades2CheatCatalog.commonToggleDefinitions.first { $0.id == rawValue }?.icon
    }
}

enum Hades2WorkbenchSection: String, CaseIterable, Identifiable {
    case values, common, boons, resources, rooms, management

    var id: String { "hades2-workbench-\(rawValue)" }
    var titleKey: String {
        switch self {
        case .values: "hades2.section.runData"
        case .common: "hades2.section.common"
        case .boons: "hades2.section.boonsAndEffects"
        case .resources: "hades2.section.resourcesAndGathering"
        case .rooms: "hades2.section.roomsAndRewards"
        case .management: "hades2.section.management"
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
}

enum Hades2ExpandedMetric: Hashable {
    case damage, rerolls, spellCharge, biomeTime
    case stat(String)

    var icon: TrainerSemanticIcon {
        let id: String = switch self {
        case .damage: "damageMultiplier"
        case .rerolls: "rerolls"
        case .spellCharge: "spellCharge"
        case .biomeTime: "biomeTime"
        case .stat(let key): key
        }
        return Hades2CheatCatalog.definition(id: id)!.icon
    }

    // Read left to right in the four-column metric grid.
    static let order: [Self] = [
        .damage, .stat("crit"), .stat("attackSpeed"), .stat("chargeSpeed"),
        .stat("attackRange"), .stat("specialRange"), .stat("castRadius"), .stat("castDuration"),
        .stat("moveSpeed"), .stat("sprintSpeed"), .stat("dashSpeed"), .stat("dashInterval"),
        .stat("manaCost"), .stat("manaRegen"), .spellCharge, .stat("grasp"),
        .stat("dodge"), .stat("enemyProjectileSpeed"), .stat("enemyDamage"), .stat("enemyHealth"),
        .rerolls, .biomeTime,
    ]

    var titleKey: String {
        switch self {
        case .damage: "hades2.feature.damageMultiplier"
        case .rerolls: "hades2.metric.rerolls"
        case .spellCharge: "hades2.metric.spellCharge"
        case .biomeTime: "hades2.metric.biomeTime"
        case let .stat(stat): "hades2.stat.\(stat)"
        }
    }
}

struct Hades2WorkbenchEntry: Identifiable {
    let id: String
    let titleKey: String
    let section: Hades2WorkbenchSection
    let shortcut: ShortcutAction?
    let icon: TrainerSemanticIcon
    var boonStat: Hades2BoonStat? { Hades2BoonStat.allCases.first { $0.labelKey == titleKey } }

    var searchKeys: [String] {
        var keys = [titleKey, section.titleKey]
        if let shortcut, shortcut.presentationKey != titleKey { keys.append(shortcut.presentationKey) }
        if shortcut == .decreaseGameSpeed { keys.append(ShortcutAction.increaseGameSpeed.presentationKey) }
        if titleKey == "hades2.spawn.exactBoons" { keys.append("hades2.shortcut.acquireExactBoon") }
        if titleKey == "hades2.traits.remove" {
            keys += ["hades2.traits.removeAllMatching", "hades2.traits.temporary.cancel", "hades2.traits.chaos.cancelPair"]
        }
        return keys
    }
}

/// Function discovery owns only stable destinations and existing label keys.
/// Choosing a result locates a section; it never performs a game action.
enum Hades2WorkbenchCatalog {
    /// One ordered registry drives default shortcut allocation, shortcut
    /// settings and function discovery. Keep this in the visible workbench order.
    static let orderedShortcutActions: [ShortcutAction] = [
        .invincibility,
        .infiniteHealth,
        .infiniteMana,
        .infiniteMoney,
        .infiniteRerolls,
        .forceEnableRerolls,
        .instantCastCooldown,
        .hexAlwaysReady,
        .infiniteAmmo,
        .autoMiniGames,
        .decreaseGameSpeed,
        .increaseGameSpeed,
        .boonRarityEnabled,
        .openSellTraits,
        .moneyMultiplierEnabled,
        .resourceMultiplierEnabled,
        .generateFlora,
        .generateMining,
        .generateDigging,
        .generateShades,
        .generateFishing,
        .matureGarden,
        .applyWorldExit,
        .applyNextOccurrence,
        .generateChamberFacility,
        .generateChaosGate,
        .spawnOlympian,
        .spawnPickup,
        .spawnSpecial,
        .disableAll,
    ]

    static func shortcutActions(in workbenchSection: Hades2WorkbenchSection) -> [ShortcutAction] {
        orderedShortcutActions.filter { section(for: $0) == workbenchSection }
    }

    static let entries: [Hades2WorkbenchEntry] = {
        var result = orderedShortcutActions.filter { $0 != .increaseGameSpeed }.map { action in
            Hades2WorkbenchEntry(id: "shortcut.\(action.rawValue)", titleKey: titleKey(for: action),
                                 section: section(for: action), shortcut: action, icon: action.icon)
        }
        let numeric: [(String, TrainerSemanticIcon)] = [
            ("hades2.vital.health", Hades2CheatCatalog.definition(id: "health")!.icon),
            ("hades2.vital.mana", Hades2CheatCatalog.definition(id: "mana")!.icon),
            ("hades2.vital.armor", Hades2CheatCatalog.definition(id: "armor")!.icon),
            ("hades2.vital.runGold", Hades2CheatCatalog.definition(id: "runGold")!.icon),
        ] + Hades2ExpandedMetric.order.map { ($0.titleKey, $0.icon) }
        let other: [(Hades2WorkbenchSection, [(String, TrainerSemanticIcon)])] = [
            (.values, numeric),
            (.boons, [
                ("hades2.traits.manager", .controls),
                ("hades2.traits.targetLevel", .level),
                ("hades2.traits.targetRarity", Hades2CheatCatalog.definition(id: "boonRarityEnabled")!.icon),
                ("hades2.traits.remainingUses", .hourglass),
                ("hades2.traits.expireNow", .hourglass),
                ("hades2.traits.remove", .trash),
                ("hades2.traits.chaos.advance", .next),
                ("hades2.feature.forceLegendary", Hades2CheatCatalog.definition(id: "forceLegendary")!.icon),
                ("hades2.feature.forceDuo", Hades2CheatCatalog.definition(id: "forceDuo")!.icon),
                ("hades2.rarity.minimum", Hades2CheatCatalog.definition(id: "boonRarityEnabled")!.icon),
                ("hades2.spawn.exactBoons", Hades2CheatCatalog.definition(id: "acquireExactBoon")!.icon),
                ("hades2.shortcut.acquireChaosPair", Hades2CheatCatalog.definition(id: "acquireChaosPair")!.icon),
                ("hades2.section.elements", .spark),
            ]),
            (.resources, Hades2GatheringFamily.allCases.map { ($0.titleKey, $0.icon) } + [
                ("hades2.resource.materials", .crystal),
                ("hades2.gathering.title", TrainerSemanticIcon.Section.inventory),
                ("hades2.gathering.restoreNative", .undo),
            ]),
            (.rooms, [
                ("hades2.chaosGate.probability", .percent),
            ]),
            (.management, [
                ("hades2.manage.profiles", TrainerSemanticIcon.Tool.profiles),
                ("hades2.saveEditor.title", TrainerSemanticIcon.Tool.saveEditor),
                ("hades2.manage.diagnostics", TrainerSemanticIcon.Tool.diagnostics),
                ("hades2.manage.prepareSigning", .signature),
                ("hades2.manage.restoreSigning", .undo),
                ("host.saveManagement", TrainerSemanticIcon.Tool.saveManagement),
                ("host.shortcutSettings", TrainerSemanticIcon.Tool.shortcuts),
                ("host.viewLog", TrainerSemanticIcon.Tool.log),
                ("host.viewLogHistory", TrainerSemanticIcon.Tool.logHistory),
                ("host.clearCompletedLogs", TrainerSemanticIcon.Tool.clearLogs),
                ("host.refreshStatus", TrainerSemanticIcon.Tool.refreshStatus),
            ]),
        ]
        for (section, entries) in other {
            result += entries.map {
                Hades2WorkbenchEntry(id: $0.0, titleKey: $0.0, section: section, shortcut: nil, icon: $0.1)
            }
        }
        result.append(Hades2WorkbenchEntry(id: "hades2.chaosGate.restoreNative",
            titleKey: "hades2.gathering.restoreNative", section: .rooms, shortcut: nil, icon: .undo))
        return result
    }()

    static func matches(_ query: String, resolving labels: (String) -> [String]) -> [Hades2WorkbenchEntry] {
        TrainerWorkbenchSearch.matches(query, entries: entries) { entry in
            entry.searchKeys.flatMap(labels)
        }
    }

    private static func titleKey(for action: ShortcutAction) -> String {
        switch action {
        case .decreaseGameSpeed, .increaseGameSpeed: "hades2.gameSpeed.title"
        case .applyWorldExit: "hades2.worldActions.modifyExit"
        case .applyNextOccurrence: "hades2.occurrence.title"
        case .generateChaosGate: "hades2.chaosGate.title"
        case .spawnOlympian: "hades2.spawn.olympianBoons"
        case .spawnPickup: "hades2.spawn.pickupRewards"
        case .spawnSpecial: "hades2.spawn.characterRewards"
        default: action.presentationKey
        }
    }

    private static func section(for action: ShortcutAction) -> Hades2WorkbenchSection {
        switch action {
        case .invincibility, .infiniteHealth, .infiniteMana, .infiniteMoney, .infiniteRerolls,
             .forceEnableRerolls, .instantCastCooldown, .hexAlwaysReady, .infiniteAmmo, .autoMiniGames,
             .decreaseGameSpeed, .increaseGameSpeed: .common
        case .boonRarityEnabled, .openSellTraits: .boons
        case .moneyMultiplierEnabled, .resourceMultiplierEnabled, .generateFlora, .generateMining,
             .generateDigging, .generateShades, .generateFishing, .matureGarden: .resources
        case .spawnOlympian, .spawnPickup, .spawnSpecial, .applyWorldExit, .applyNextOccurrence,
             .generateChamberFacility, .generateChaosGate: .rooms
        case .disableAll: .management
        }
    }
}
