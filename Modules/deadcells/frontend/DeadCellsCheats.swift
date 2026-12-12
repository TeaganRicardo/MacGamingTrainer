import TrainerCore

/// Standard controls in display order. The same entries feed search and shortcuts.
enum DeadCellsCheats {
    private static func setting(
        _ id: String, _ icon: String, kind: TrainerCheatKind = .toggle,
        label: String? = nil, help: String? = nil
    ) -> TrainerCheatDefinition {
        TrainerCheatDefinition(
            id: id, kind: kind, label: .key(label ?? "deadcells.feature.\(id)"),
            help: help.map(TrainerCheatLabel.key), icon: icon,
            action: .init(command: DeadCellsCommand.setDesired.rawValue,
                          secondaryCommand: DeadCellsCommand.liveSet.rawValue, valueParam: "value"),
            shortcutID: kind == .toggle ? id : nil
        )
    }

    private static func action(
        _ id: String, _ icon: String, _ command: DeadCellsCommand,
        help: Bool = false, shortcut: Bool = true
    ) -> TrainerCheatDefinition {
        TrainerCheatDefinition(
            id: id, kind: .oneShot, label: .key("deadcells.feature.\(id)"),
            help: help ? .key("deadcells.feature.\(id).help") : nil, icon: icon,
            action: .init(command: command.rawValue), shortcutID: shortcut ? id : nil
        )
    }

    static let invincibility = setting("invincibility", TrainerSemanticIcon.Concept.protection)
    static let infiniteHealth = setting("infiniteHealth", TrainerSemanticIcon.Concept.vitality)
    static let noSkillCooldowns = setting("noSkillCooldowns", TrainerSemanticIcon.Concept.timer, help: "deadcells.feature.noSkillCooldowns.help")
    static let infiniteAmmo = setting("infiniteAmmo", DeadCellsIcon.ammo, help: "deadcells.feature.infiniteAmmo.help")
    static let rapidFire = setting("rapidFire", TrainerSemanticIcon.Concept.actionSpeed, help: "deadcells.feature.rapidFire.help")
    static let invisible = setting("invisible", DeadCellsIcon.invisible, help: "deadcells.feature.invisible.help")
    static let infiniteGold = setting("infiniteGold", TrainerSemanticIcon.Concept.currency, help: "deadcells.feature.infiniteGold.help")
    static let infiniteCells = setting("infiniteCells", TrainerSemanticIcon.Concept.item, help: "deadcells.feature.infiniteCells.help")
    static let noMalaise = setting("noMalaise", DeadCellsIcon.malaise)
    static let freezeTimer = setting("freezeTimer", DeadCellsIcon.freezeTimer)
    static let infiniteFlasks = setting("infiniteFlasks", DeadCellsIcon.flask)
    static let unlimitedJumps = setting("unlimitedJumps", DeadCellsIcon.jumps)
    static let oneHitKills = setting("oneHitKills", TrainerSemanticIcon.Concept.impact, help: "deadcells.feature.oneHitKills.help")
    static let noKnockback = setting("noKnockback", DeadCellsIcon.noKnockback, help: "deadcells.feature.noKnockback.help")
    static let freeMovement = setting("freeMovement", DeadCellsIcon.freeMovement)
    static let blueprintDropChance = setting("blueprintDropChance", DeadCellsIcon.blueprint, kind: .value, label: "deadcells.field.blueprintDropChance", help: "deadcells.blueprintChance.help")
    static let damageMultiplier = setting("damageMultiplier", TrainerSemanticIcon.Concept.impact, kind: .value, help: "deadcells.damageMultiplier.help")
    static let cellsMultiplier = setting("cellsMultiplier", TrainerSemanticIcon.Concept.item, kind: .value, label: "deadcells.field.cellsMultiplier", help: "deadcells.cellsMultiplier.help")
    static let movementSpeed = setting("movementSpeed", TrainerSemanticIcon.Concept.movement, kind: .value, help: "deadcells.movementSpeed.help")
    static let gameSpeed = setting("gameSpeed", TrainerSemanticIcon.Concept.timeScale, kind: .value, help: "deadcells.feature.gameSpeed.help")
    static let refillFlasks = action("refillFlasks", DeadCellsIcon.flask, .liveRefillFlasks)
    static let liftCurse = action("liftCurse", DeadCellsIcon.curse, .liveSet)
    static let clearMalaise = action("clearMalaise", DeadCellsIcon.malaise, .liveSet)
    static let addScroll = action("addScroll", DeadCellsIcon.scroll, .liveAddScroll, help: true)
    static let revealMap = action("revealMap", DeadCellsIcon.map, .liveEncounter)
    static let refreshShop = action("refreshShop", DeadCellsIcon.shop, .liveRefreshShop, help: true)
    static let teleportToExit = action("teleportToExit", DeadCellsIcon.teleportToExit, .liveEncounter)
    static let restockShop = action("restockShop", DeadCellsIcon.shop, .liveRestockShop, help: true)
    static let resetMutations = action("resetMutations", DeadCellsIcon.reset, .liveResetMutations, help: true, shortcut: false)
    static let makeLegendary = action("makeLegendary", DeadCellsIcon.legendary, .liveMakeLegendary, help: true, shortcut: false)
    static let reforge = action("reforge", DeadCellsIcon.reforge, .liveReforge, help: true, shortcut: false)
    static let collectorProgress = action("collectorProgress", DeadCellsIcon.collector, .liveCompleteCollector, help: true, shortcut: false)

    static let commonToggles = [
        invincibility, infiniteHealth, noSkillCooldowns, infiniteAmmo, rapidFire,
        invisible, infiniteGold, infiniteCells, noMalaise, freezeTimer,
    ]
    static let runToggles = [infiniteFlasks, unlimitedJumps, oneHitKills, noKnockback, freeMovement]
    static let expandedSettings = [blueprintDropChance, damageMultiplier, cellsMultiplier, movementSpeed]
    static let runActions = [
        refillFlasks, liftCurse, clearMalaise, addScroll, revealMap, refreshShop, teleportToExit, restockShop,
    ]
    static let catalog = TrainerCheatCatalog(
        definitions: commonToggles + runToggles + expandedSettings + [gameSpeed] + runActions
            + [resetMutations, makeLegendary, reforge, collectorProgress]
    )
}
