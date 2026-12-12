import Foundation
import TrainerCore

enum Hades2BoonStat: String, CaseIterable {
    case castRadius, castDuration, attackRange, specialRange
    case dashInterval, manaCost, enemyProjectileSpeed

    var labelKey: String { "hades2.stat.\(rawValue)" }
    var usesSeconds: Bool { self == .castDuration || self == .dashInterval }
    var unavailableKey: String {
        switch self {
        case .castRadius, .castDuration: "hades2.stat.castUnavailable"
        case .attackRange, .specialRange: "hades2.stat.combatUnavailable"
        case .dashInterval: "hades2.stat.dashIntervalUnavailable"
        case .manaCost: "hades2.stat.manaUnavailable"
        case .enemyProjectileSpeed: "hades2.stat.projectileUnavailable"
        }
    }
    var icon: TrainerSemanticIcon {
        switch self {
        case .castRadius: .wideField
        case .castDuration: .hourglass
        case .attackRange: .sector
        case .specialRange: .waves
        case .dashInterval: .dash
        case .manaCost: .notchedDrop
        case .enemyProjectileSpeed: .comet
        }
    }
    var definition: TrainerCheatDefinition {
        TrainerCheatDefinition(
            id: rawValue, kind: .value, label: .key(labelKey), icon: icon,
            action: TrainerCheatActionSpec(command: "set_stat", valueParam: "value")
        )
    }
}

package enum Hades2CheatCatalog {
    package static let commonToggleDefinitions: [TrainerCheatDefinition] = [
        TrainerCheatDefinition(
            id: "invincibility",
            kind: .toggle,
            label: .key("hades2.feature.invincibility"),
            icon: .shield,
            action: TrainerCheatActionSpec(command: "set_desired", valueParam: "value"),
            shortcutID: "invincibility",
            aliases: ["godMode"]
        ),
        TrainerCheatDefinition(
            id: "infiniteHealth",
            kind: .toggle,
            label: .key("hades2.feature.infiniteHealth"),
            icon: .heart,
            action: TrainerCheatActionSpec(command: "set_desired", valueParam: "value"),
            shortcutID: "infiniteHealth"
        ),
        TrainerCheatDefinition(
            id: "infiniteMana",
            kind: .toggle,
            label: .key("hades2.feature.infiniteMana"),
            icon: .drop,
            action: TrainerCheatActionSpec(command: "set_desired", valueParam: "value"),
            shortcutID: "infiniteMana"
        ),
        TrainerCheatDefinition(
            id: "infiniteMoney",
            kind: .toggle,
            label: .key("hades2.feature.infiniteMoney"),
            help: .key("hades2.feature.infiniteMoney.help"),
            icon: .coin,
            action: TrainerCheatActionSpec(command: "set_desired", valueParam: "value"),
            shortcutID: "infiniteMoney"
        ),
        TrainerCheatDefinition(
            id: "infiniteRerolls",
            kind: .toggle,
            label: .key("hades2.feature.infiniteRerolls"),
            help: .key("hades2.feature.infiniteRerolls.help"),
            icon: .dice,
            action: TrainerCheatActionSpec(command: "set_desired", valueParam: "value"),
            shortcutID: "infiniteRerolls"
        ),
        TrainerCheatDefinition(
            id: "forceEnableRerolls",
            kind: .toggle,
            label: .key("hades2.feature.forceEnableRerolls"),
            icon: .unlock,
            action: TrainerCheatActionSpec(command: "set_desired", valueParam: "value"),
            shortcutID: "forceEnableRerolls"
        ),
        TrainerCheatDefinition(
            id: "instantCastCooldown",
            kind: .toggle,
            label: .key("hades2.feature.instantCastCooldown"),
            icon: .field,
            action: TrainerCheatActionSpec(command: "set_desired", valueParam: "value"),
            shortcutID: "instantCastCooldown"
        ),
        TrainerCheatDefinition(
            id: "hexAlwaysReady",
            kind: .toggle,
            label: .key("hades2.feature.hexAlwaysReady"),
            icon: .moon,
            action: TrainerCheatActionSpec(command: "set_desired", valueParam: "value"),
            shortcutID: "hexAlwaysReady"
        ),
        TrainerCheatDefinition(
            id: "infiniteAmmo",
            kind: .toggle,
            label: .key("hades2.feature.infiniteAmmo"),
            icon: .charges,
            action: TrainerCheatActionSpec(command: "set_desired", valueParam: "value"),
            shortcutID: "infiniteAmmo"
        ),
        TrainerCheatDefinition(
            id: "autoMiniGames",
            kind: .toggle,
            label: .key("hades2.feature.autoMiniGames"),
            icon: .controller,
            action: TrainerCheatActionSpec(command: "set_desired", valueParam: "value"),
            shortcutID: "autoMiniGames"
        ),
    ]

    package static let multiplierToggleDefinitions: [TrainerCheatDefinition] = [
        TrainerCheatDefinition(
            id: "moneyMultiplierEnabled",
            kind: .toggle,
            label: .key("hades2.feature.moneyMultiplier"),
            icon: .coinStacks,
            action: TrainerCheatActionSpec(command: "set_desired", valueParam: "value"),
            shortcutID: "moneyMultiplierEnabled"
        ),
        TrainerCheatDefinition(
            id: "resourceMultiplierEnabled",
            kind: .toggle,
            label: .key("hades2.feature.resourceMultiplier"),
            icon: .crystals,
            action: TrainerCheatActionSpec(command: "set_desired", valueParam: "value"),
            shortcutID: "resourceMultiplierEnabled"
        ),
    ]

    private static let boonToggleDefinitions: [TrainerCheatDefinition] = [
        TrainerCheatDefinition(
            id: "boonRarityEnabled",
            kind: .toggle,
            label: .key("hades2.feature.boonRarity"),
            icon: .starBase,
            action: TrainerCheatActionSpec(command: "set_desired", valueParam: "value"),
            shortcutID: "boonRarityEnabled"
        ),
        TrainerCheatDefinition(
            id: "forceLegendary",
            kind: .toggle,
            label: .key("hades2.feature.forceLegendary"),
            icon: .crown,
            action: TrainerCheatActionSpec(command: "set_boon_rarity_desired", valueParam: "forceLegendary"),
            shortcutID: nil
        ),
        TrainerCheatDefinition(
            id: "forceDuo",
            kind: .toggle,
            label: .key("hades2.feature.forceDuo"),
            icon: .twinStars,
            action: TrainerCheatActionSpec(command: "set_boon_rarity_desired", valueParam: "forceDuo"),
            shortcutID: nil
        ),
    ]

    package static let statDefinitions: [TrainerCheatDefinition] = [
        TrainerCheatDefinition(
            id: "grasp",
            kind: .value,
            label: .key("hades2.stat.grasp"),
            icon: .profile,
            action: TrainerCheatActionSpec(command: "set_stat", valueParam: "value")
        ),
        TrainerCheatDefinition(
            id: "dodge",
            kind: .value,
            label: .key("hades2.stat.dodge"),
            icon: .dodge,
            action: TrainerCheatActionSpec(command: "set_stat", valueParam: "value")
        ),
        TrainerCheatDefinition(
            id: "crit",
            kind: .value,
            label: .key("hades2.stat.crit"),
            icon: .sharpStar,
            action: TrainerCheatActionSpec(command: "set_stat", valueParam: "value")
        ),
        TrainerCheatDefinition(
            id: "enemyDamage",
            kind: .value,
            label: .key("hades2.stat.enemyDamage"),
            icon: .enemyBurst,
            action: TrainerCheatActionSpec(command: "set_stat", valueParam: "value")
        ),
        TrainerCheatDefinition(
            id: "enemyHealth",
            kind: .value,
            label: .key("hades2.stat.enemyHealth"),
            icon: .enemyHeart,
            action: TrainerCheatActionSpec(command: "set_stat", valueParam: "value")
        ),
        TrainerCheatDefinition(
            id: "chargeSpeed",
            kind: .value,
            label: .key("hades2.stat.chargeSpeed"),
            icon: .bolt,
            action: TrainerCheatActionSpec(command: "set_stat", valueParam: "value")
        ),
        TrainerCheatDefinition(
            id: "moveSpeed",
            kind: .value,
            label: .key("hades2.stat.moveSpeed"),
            icon: .shoe,
            action: TrainerCheatActionSpec(command: "set_stat", valueParam: "value")
        ),
        TrainerCheatDefinition(
            id: "sprintSpeed",
            kind: .value,
            label: .key("hades2.stat.sprintSpeed"),
            icon: .wingedShoe,
            action: TrainerCheatActionSpec(command: "set_stat", valueParam: "value")
        ),
        TrainerCheatDefinition(
            id: "dashSpeed",
            kind: .value,
            label: .key("hades2.stat.dashSpeed"),
            icon: .dash,
            action: TrainerCheatActionSpec(command: "set_stat", valueParam: "value")
        ),
        TrainerCheatDefinition(
            id: "attackSpeed",
            kind: .value,
            label: .key("hades2.stat.attackSpeed"),
            icon: .slashes,
            action: TrainerCheatActionSpec(command: "set_stat", valueParam: "value")
        ),
        TrainerCheatDefinition(
            id: "manaRegen",
            kind: .value,
            label: .key("hades2.stat.manaRegen"),
            icon: .drops,
            action: TrainerCheatActionSpec(command: "set_stat", valueParam: "value")
        ),
    ] + Hades2BoonStat.allCases.map(\.definition)

    private static let valueDefinitions: [TrainerCheatDefinition] = [
        TrainerCheatDefinition(
            id: "gameSpeed",
            kind: .value,
            label: .key("hades2.gameSpeed.title"),
            help: .key("hades2.gameSpeed.hint"),
            icon: .speedometer,
            action: TrainerCheatActionSpec(command: "set_desired", valueParam: "value")
        ),
        TrainerCheatDefinition(
            id: "damageMultiplier",
            kind: .value,
            label: .key("hades2.feature.damageMultiplier"),
            icon: .burst,
            action: TrainerCheatActionSpec(command: "set_desired", valueParam: "value")
        ),
        TrainerCheatDefinition(
            id: "moneyMultiplier",
            kind: .value,
            label: .key("hades2.feature.moneyMultiplier"),
            icon: .coinStacks,
            action: TrainerCheatActionSpec(command: "set_desired", valueParam: "value")
        ),
        TrainerCheatDefinition(
            id: "resourceMultiplier",
            kind: .value,
            label: .key("hades2.feature.resourceMultiplier"),
            icon: .crystals,
            action: TrainerCheatActionSpec(command: "set_desired", valueParam: "value")
        ),
        TrainerCheatDefinition(
            id: "health",
            kind: .value,
            label: .key("hades2.vital.health"),
            icon: .heart,
            action: TrainerCheatActionSpec(command: "set_vital", valueParam: "value")
        ),
        TrainerCheatDefinition(
            id: "mana",
            kind: .value,
            label: .key("hades2.vital.mana"),
            icon: .drop,
            action: TrainerCheatActionSpec(command: "set_vital", valueParam: "value")
        ),
        TrainerCheatDefinition(
            id: "armor",
            kind: .value,
            label: .key("hades2.vital.armor"),
            icon: .armor,
            action: TrainerCheatActionSpec(command: "set_vital", valueParam: "value")
        ),
        TrainerCheatDefinition(
            id: "runGold",
            kind: .value,
            label: .key("hades2.vital.runGold"),
            icon: .coin,
            action: TrainerCheatActionSpec(command: "set_resource", valueParam: "amount")
        ),
        TrainerCheatDefinition(
            id: "rerolls",
            kind: .value,
            label: .key("hades2.metric.rerolls"),
            icon: .dice,
            action: TrainerCheatActionSpec(command: "set_rerolls", valueParam: "amount")
        ),
        TrainerCheatDefinition(
            id: "spellCharge",
            kind: .value,
            label: .key("hades2.metric.spellCharge"),
            icon: .moonCharge,
            action: TrainerCheatActionSpec(command: "set_counter", valueParam: "value")
        ),
        TrainerCheatDefinition(
            id: "biomeTime",
            kind: .value,
            label: .key("hades2.metric.biomeTime"),
            icon: .timer,
            action: TrainerCheatActionSpec(command: "set_counter", valueParam: "value")
        ),
    ] + statDefinitions

    private static let lockDefinitions: [TrainerCheatDefinition] = [
        TrainerCheatDefinition(
            id: "healthLock",
            kind: .lock,
            label: .key("hades2.lock.health"),
            icon: .heart,
            action: TrainerCheatActionSpec(command: "lock_vital", valueParam: "locked")
        ),
        TrainerCheatDefinition(
            id: "manaLock",
            kind: .lock,
            label: .key("hades2.lock.mana"),
            icon: .drop,
            action: TrainerCheatActionSpec(command: "lock_vital", valueParam: "locked")
        ),
        TrainerCheatDefinition(
            id: "armorLock",
            kind: .lock,
            label: .key("hades2.lock.armor"),
            icon: .armor,
            action: TrainerCheatActionSpec(command: "lock_vital", valueParam: "locked")
        ),
        TrainerCheatDefinition(
            id: "moneyLock",
            kind: .lock,
            label: .key("hades2.lock.money"),
            icon: .coin,
            action: TrainerCheatActionSpec(command: "lock_resource", valueParam: "locked")
        ),
        TrainerCheatDefinition(
            id: "rerollsLock",
            kind: .lock,
            label: .key("hades2.lock.rerolls"),
            icon: .dice,
            action: TrainerCheatActionSpec(command: "lock_rerolls", valueParam: "locked")
        ),
        TrainerCheatDefinition(
            id: "biomeTimeLock",
            kind: .lock,
            label: .key("hades2.lock.biomeTime"),
            icon: .timer,
            action: TrainerCheatActionSpec(command: "lock_biome_time", valueParam: "locked")
        ),
    ]

    private static let oneShotDefinitions: [TrainerCheatDefinition] = [
        TrainerCheatDefinition(
            id: "matureGarden",
            kind: .oneShot,
            label: .key("hades2.garden.title"),
            help: .key("hades2.garden.help"),
            icon: .flower,
            action: TrainerCheatActionSpec(command: "mature_garden"),
            shortcutID: "matureGarden"
        ),
        TrainerCheatDefinition(
            id: "generateFlora",
            kind: .oneShot,
            label: .key("hades2.shortcut.generateFlora"),
            icon: .sprout,
            action: TrainerCheatActionSpec(command: "generate_gathering"),
            shortcutID: "generateFlora"
        ),
        TrainerCheatDefinition(
            id: "generateMining",
            kind: .oneShot,
            label: .key("hades2.shortcut.generateMining"),
            icon: .ore,
            action: TrainerCheatActionSpec(command: "generate_gathering"),
            shortcutID: "generateMining"
        ),
        TrainerCheatDefinition(
            id: "generateDigging",
            kind: .oneShot,
            label: .key("hades2.shortcut.generateDigging"),
            icon: .shovel,
            action: TrainerCheatActionSpec(command: "generate_gathering"),
            shortcutID: "generateDigging"
        ),
        TrainerCheatDefinition(
            id: "generateShades",
            kind: .oneShot,
            label: .key("hades2.shortcut.generateShades"),
            icon: .ghost,
            action: TrainerCheatActionSpec(command: "generate_gathering"),
            shortcutID: "generateShades"
        ),
        TrainerCheatDefinition(
            id: "generateFishing",
            kind: .oneShot,
            label: .key("hades2.shortcut.generateFishing"),
            icon: .fish,
            action: TrainerCheatActionSpec(command: "generate_gathering"),
            shortcutID: "generateFishing"
        ),
        TrainerCheatDefinition(
            id: "applyWorldExit",
            kind: .oneShot,
            label: .key("hades2.shortcut.applyWorldExit"),
            icon: .exit,
            action: TrainerCheatActionSpec(command: "apply_world_exit"),
            shortcutID: "applyWorldExit",
            aliases: ["applyNextRoomReward"]
        ),
        TrainerCheatDefinition(
            id: "applyNextOccurrence",
            kind: .oneShot,
            label: .key("hades2.shortcut.applyNextOccurrence"),
            icon: .walk,
            action: TrainerCheatActionSpec(command: "apply_world_occurrence"),
            shortcutID: "applyNextOccurrence"
        ),
        TrainerCheatDefinition(
            id: "generateChamberFacility",
            kind: .oneShot,
            label: .key("hades2.facility.title"),
            icon: .pavilion,
            action: TrainerCheatActionSpec(command: "generate_chamber_facility"),
            shortcutID: "generateChamberFacility"
        ),
        TrainerCheatDefinition(
            id: "generateChaosGate",
            kind: .oneShot,
            label: .key("hades2.chaosGate.generate"),
            help: .key("hades2.chaosGate.generateHelp"),
            icon: .portal,
            action: TrainerCheatActionSpec(command: "generate_chaos_gate"),
            shortcutID: "generateChaosGate"
        ),
        TrainerCheatDefinition(
            id: "spawnReward",
            kind: .oneShot,
            label: .key("hades2.spawn.olympianBoons"),
            icon: .spark,
            action: TrainerCheatActionSpec(command: "spawn_reward"),
            shortcutID: "spawnOlympian"
        ),
        TrainerCheatDefinition(
            id: "spawnPickup",
            kind: .oneShot,
            label: .key("hades2.spawn.pickupRewards"),
            icon: .dropCrystal,
            action: TrainerCheatActionSpec(command: "spawn_reward"),
            shortcutID: "spawnPickup"
        ),
        TrainerCheatDefinition(
            id: "spawnSpecial",
            kind: .oneShot,
            label: .key("hades2.spawn.characterRewards"),
            icon: .person,
            action: TrainerCheatActionSpec(command: "spawn_reward"),
            shortcutID: "spawnSpecial"
        ),
        TrainerCheatDefinition(
            id: "acquireExactBoon",
            kind: .oneShot,
            label: .key("hades2.spawn.exactBoons"),
            icon: .focus,
            action: TrainerCheatActionSpec(command: "spawn_reward"),
            shortcutID: "acquireExactBoon"
        ),
        TrainerCheatDefinition(
            id: "acquireChaosPair",
            kind: .oneShot,
            label: .key("hades2.shortcut.acquireChaosPair"),
            icon: .splitCircle,
            action: TrainerCheatActionSpec(command: "acquire_chaos_pair"),
            shortcutID: "acquireChaosPair"
        ),
        TrainerCheatDefinition(
            id: "openSellTraits",
            kind: .oneShot,
            label: .key("hades2.spawn.purgingPool"),
            icon: .pool,
            action: TrainerCheatActionSpec(command: "open_sell_traits"),
            shortcutID: "openSellTraits"
        ),
        TrainerCheatDefinition(
            id: "disableAll",
            kind: .oneShot,
            label: .key("host.disableAll"),
            icon: .power,
            action: TrainerCheatActionSpec(command: "disable_all"),
            shortcutID: "disableAll"
        ),
    ]

    package static let catalog = TrainerCheatCatalog(
        definitions: commonToggleDefinitions
            + [boonToggleDefinitions[0], boonToggleDefinitions[1], boonToggleDefinitions[2]]
            + multiplierToggleDefinitions
            + valueDefinitions
            + lockDefinitions
            + oneShotDefinitions,
        retiredIDs: ["gardenQoL", "damageEnabled"]
    )

    package static func definition(id: String) -> TrainerCheatDefinition? {
        catalog.definition(id: id)
    }

    package static let legacyAliases: [String: String] = catalog.legacyAliasMap()
}
