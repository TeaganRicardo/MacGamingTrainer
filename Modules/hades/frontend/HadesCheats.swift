import Foundation
import TrainerCore

package enum HadesCheatCatalog {
    package static let catalog = TrainerCheatCatalog(
        definitions: [
            TrainerCheatDefinition(
                id: "invincibility",
                kind: .toggle,
                label: .key("hades.invincibility"),
                help: .key("hades.invincibilityHelp"),
                icon: .shield,
                action: TrainerCheatActionSpec(command: "set_feature", valueParam: "value"),
                shortcutID: "invincibility"
            ),
            TrainerCheatDefinition(
                id: "infiniteHealth",
                kind: .toggle,
                label: .key("hades.infiniteHealth"),
                help: .key("hades.infiniteHealthHelp"),
                icon: .heart,
                action: TrainerCheatActionSpec(command: "set_feature", valueParam: "value"),
                shortcutID: "infiniteHealth",
                aliases: ["fullHealth"]
            ),
            TrainerCheatDefinition(
                id: "infiniteMoney",
                kind: .toggle,
                label: .key("hades.infiniteMoney"),
                help: .key("hades.noConsumptionHelp"),
                icon: .coin,
                action: TrainerCheatActionSpec(command: "set_feature", valueParam: "value"),
                shortcutID: "infiniteMoney",
                aliases: ["moneyNoDecrease"]
            ),
            TrainerCheatDefinition(
                id: "infiniteRerolls",
                kind: .toggle,
                label: .key("hades.infiniteRerolls"),
                help: .key("hades.noConsumptionHelp"),
                icon: .dice,
                action: TrainerCheatActionSpec(command: "set_feature", valueParam: "value"),
                shortcutID: "infiniteRerolls",
                aliases: ["rerollsNoDecrease"]
            ),
            TrainerCheatDefinition(
                id: "fullGodGauge",
                kind: .toggle,
                label: .key("hades.fullGodGauge"),
                help: .key("hades.fullGodGaugeHelp"),
                icon: .fullGauge,
                action: TrainerCheatActionSpec(command: "set_feature", valueParam: "value"),
                shortcutID: "fullGodGauge"
            ),
            TrainerCheatDefinition(
                id: "infiniteAmmo",
                kind: .toggle,
                label: .key("hades.infiniteAmmo"),
                help: .key("hades.infiniteAmmoHelp"),
                icon: .charges,
                action: TrainerCheatActionSpec(command: "set_feature", valueParam: "value"),
                shortcutID: "infiniteAmmo"
            ),
            TrainerCheatDefinition(
                id: "forceEnableRerolls",
                kind: .toggle,
                label: .key("hades.forceEnableRerolls"),
                help: .key("hades.forceEnableRerollsHelp"),
                icon: .unlock,
                action: TrainerCheatActionSpec(command: "set_feature", valueParam: "value"),
                shortcutID: "forceEnableRerolls",
                aliases: ["forceRerolls"]
            ),
            TrainerCheatDefinition(
                id: "autoFishing",
                kind: .toggle,
                label: .key("hades.autoFishing"),
                help: .key("hades.autoFishingHelp"),
                icon: .fish,
                action: TrainerCheatActionSpec(command: "set_feature", valueParam: "value"),
                shortcutID: "autoFishing"
            ),
            TrainerCheatDefinition(
                id: "freezeTightDeadline",
                kind: .toggle,
                label: .key("hades.freezeTightDeadline"),
                help: .key("hades.freezeTightDeadlineHelp"),
                icon: .timerOff,
                action: TrainerCheatActionSpec(command: "set_feature", valueParam: "value"),
                shortcutID: "freezeTightDeadline"
            ),
            TrainerCheatDefinition(
                id: "boonRarityEnabled",
                kind: .toggle,
                label: .key("hades.boonRarityEnabled"),
                help: .key("hades.boonRarityHelp"),
                icon: .starBase,
            action: TrainerCheatActionSpec(command: "set_feature", valueParam: "value"),
            shortcutID: "boonRarityEnabled"
        ),
        TrainerCheatDefinition(
            id: "moneyMultiplierEnabled",
            kind: .toggle,
            label: .key("hades.moneyMultiplier"),
            help: .key("hades.moneyMultiplierHelp"),
            icon: .coinStacks,
            action: TrainerCheatActionSpec(command: "set_feature", valueParam: "value"),
            shortcutID: "moneyMultiplierEnabled"
        ),
        TrainerCheatDefinition(
            id: "resourceMultiplierEnabled",
            kind: .toggle,
            label: .key("hades.resourceMultiplier"),
            help: .key("hades.resourceMultiplierHelp"),
            icon: .crystals,
            action: TrainerCheatActionSpec(command: "set_feature", valueParam: "value"),
            shortcutID: "resourceMultiplierEnabled"
        ),
            TrainerCheatDefinition(
                id: "forceLegendary",
                kind: .toggle,
                label: .key("hades.rarity.forceLegendary"),
                icon: .crown,
                action: TrainerCheatActionSpec(command: "set_boon_rarity", valueParam: "forceLegendary")
            ),
            TrainerCheatDefinition(
                id: "forceDuo",
                kind: .toggle,
                label: .key("hades.rarity.forceDuo"),
                icon: .twinStars,
                action: TrainerCheatActionSpec(command: "set_boon_rarity", valueParam: "forceDuo")
            ),
            TrainerCheatDefinition(
                id: "gameSpeed",
                kind: .value,
                label: .key("hades.gameSpeed"),
                help: .key("hades.gameSpeed.hint"),
                icon: .speedometer,
                action: TrainerCheatActionSpec(command: "set_feature", valueParam: "value")
            ),
            TrainerCheatDefinition(
                id: "damageMultiplier",
                kind: .value,
                label: .key("hades.damageMultiplier"),
                icon: .burst,
                action: TrainerCheatActionSpec(command: "set_feature", valueParam: "value")
            ),
            TrainerCheatDefinition(
                id: "incomingDamageMultiplier",
                kind: .value,
                label: .key("hades.incomingDamageMultiplier"),
                icon: .inwardShield,
                action: TrainerCheatActionSpec(command: "set_feature", valueParam: "value")
            ),
            TrainerCheatDefinition(
                id: "moveSpeedMultiplier",
                kind: .value,
                label: .key("hades.moveSpeedMultiplier"),
                icon: .shoe,
                action: TrainerCheatActionSpec(command: "set_feature", valueParam: "value")
            ),
            TrainerCheatDefinition(
                id: "attackSpeedMultiplier",
                kind: .value,
                label: .key("hades.attackSpeedMultiplier"),
                icon: .slashes,
                action: TrainerCheatActionSpec(command: "set_feature", valueParam: "value")
            ),
            TrainerCheatDefinition(
                id: "dashBonus",
                kind: .value,
                label: .key("hades.dashBonus"),
                icon: .dash,
                action: TrainerCheatActionSpec(command: "set_feature", valueParam: "value")
            ),
            TrainerCheatDefinition(
                id: "dodgeBonus",
                kind: .value,
                label: .key("hades.dodgeBonus"),
                icon: .dodge,
                action: TrainerCheatActionSpec(command: "set_feature", valueParam: "value")
            ),
            TrainerCheatDefinition(
                id: "dashIntervalMultiplier",
                kind: .value,
                label: .key("hades.dashIntervalMultiplier"),
                icon: .dash,
                action: TrainerCheatActionSpec(command: "set_feature", valueParam: "value")
            ),
            TrainerCheatDefinition(
                id: "criticalBonus",
                kind: .value,
                label: .key("hades.criticalBonus"),
                icon: .sharpStar,
                action: TrainerCheatActionSpec(command: "set_feature", valueParam: "value")
            ),
            TrainerCheatDefinition(
                id: "enemyProjectileSpeedMultiplier",
                kind: .value,
                label: .key("hades.enemyProjectileSpeedMultiplier"),
                icon: .comet,
                action: TrainerCheatActionSpec(command: "set_feature", valueParam: "value")
            ),
            TrainerCheatDefinition(
                id: "enemyHealthMultiplier",
                kind: .value,
                label: .key("hades.enemyHealthMultiplier"),
                icon: .enemyHeart,
                action: TrainerCheatActionSpec(command: "set_feature", valueParam: "value")
            ),
            TrainerCheatDefinition(
                id: "attackHitboxMultiplier",
                kind: .value,
                label: .key("hades.attackHitboxMultiplier"),
                help: .key("hades.attackHitboxMultiplier.help"),
                icon: .sector,
                action: TrainerCheatActionSpec(command: "set_feature", valueParam: "value")
            ),
            TrainerCheatDefinition(
                id: "specialHitboxMultiplier",
                kind: .value,
                label: .key("hades.specialHitboxMultiplier"),
                help: .key("hades.specialHitboxMultiplier.help"),
                icon: .wideField,
                action: TrainerCheatActionSpec(command: "set_feature", valueParam: "value")
            ),
            TrainerCheatDefinition(
                id: "castDurationMultiplier",
                kind: .value,
                label: .key("hades.castDurationMultiplier"),
                help: .key("hades.castDurationMultiplier.help"),
                icon: .timer,
                action: TrainerCheatActionSpec(command: "set_feature", valueParam: "value")
            ),
            TrainerCheatDefinition(
                id: "moneyMultiplier",
                kind: .value,
                label: .key("hades.moneyMultiplier"),
                icon: .coinStacks,
                action: TrainerCheatActionSpec(command: "set_feature", valueParam: "value")
            ),
            TrainerCheatDefinition(
                id: "resourceMultiplier",
                kind: .value,
                label: .key("hades.resourceMultiplier"),
                icon: .crystals,
                action: TrainerCheatActionSpec(command: "set_feature", valueParam: "value")
            ),
            TrainerCheatDefinition(
                id: "health",
                kind: .value,
                label: .key("hades.health"),
                icon: .heart,
                action: TrainerCheatActionSpec(command: "set_value", valueParam: "value")
            ),
            TrainerCheatDefinition(
                id: "maxHealth",
                kind: .value,
                label: .key("hades.maxHealth"),
                icon: .cappedHeart,
                action: TrainerCheatActionSpec(command: "set_value", valueParam: "value")
            ),
            TrainerCheatDefinition(
                id: "money",
                kind: .value,
                label: .key("hades.money"),
                icon: .coin,
                action: TrainerCheatActionSpec(command: "set_value", valueParam: "value")
            ),
            TrainerCheatDefinition(
                id: "rerolls",
                kind: .value,
                label: .key("hades.rerolls"),
                icon: .dice,
                action: TrainerCheatActionSpec(command: "set_value", valueParam: "value")
            ),
            TrainerCheatDefinition(
                id: "godGauge",
                kind: .value,
                label: .key("hades.godGauge"),
                icon: .gauge,
                action: TrainerCheatActionSpec(command: "set_value", valueParam: "value")
            ),
            TrainerCheatDefinition(
                id: "healthLock",
                kind: .lock,
                label: .key("hades.feature.lock.health"),
                icon: .heart,
                action: TrainerCheatActionSpec(command: "lock_vital", valueParam: "locked")
            ),
            TrainerCheatDefinition(
                id: "moneyLock",
                kind: .lock,
                label: .key("hades.feature.lock.money"),
                icon: .coin,
                action: TrainerCheatActionSpec(command: "lock_resource", valueParam: "locked")
            ),
            TrainerCheatDefinition(
                id: "rerollsLock",
                kind: .lock,
                label: .key("hades.feature.lock.rerolls"),
                icon: .dice,
                action: TrainerCheatActionSpec(command: "lock_rerolls", valueParam: "locked")
            ),
            TrainerCheatDefinition(
                id: "generateFishing",
                kind: .oneShot,
                label: .key("hades.generateFishing"),
                help: .key("hades.fishingHelp"),
                icon: .fish,
                action: TrainerCheatActionSpec(command: "generate_fishing"),
                shortcutID: "generateFishing"
            ),
            TrainerCheatDefinition(
                id: "generateChaosGate",
                kind: .oneShot,
                label: .key("hades.generateChaosGate"),
                help: .key("hades.chaosGateHelp"),
                icon: .portal,
                action: TrainerCheatActionSpec(command: "generate_chaos_gate"),
                shortcutID: "generateChaosGate"
            ),
            TrainerCheatDefinition(
                id: "spawnReward",
                kind: .oneShot,
                label: .key("hades.spawnReward"),
                icon: .gift,
                action: TrainerCheatActionSpec(command: "spawn_reward")
            ),
            TrainerCheatDefinition(
                id: "gainResource",
                kind: .oneShot,
                label: .key("hades.gainResource"),
                icon: .addCrystal,
                action: TrainerCheatActionSpec(command: "gain_resource")
            ),
            TrainerCheatDefinition(
                id: "openSellTraits",
                kind: .oneShot,
                label: .key("hades.shortcut.openPurgingPool"),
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
    )

    package static func definition(id: String) -> TrainerCheatDefinition? {
        catalog.definition(id: id)
    }

    package static let legacyAliases: [String: String] = catalog.legacyAliasMap()
}
