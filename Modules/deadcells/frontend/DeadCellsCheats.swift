import TrainerCore

/// Standard controls in display order. The same entries feed search and shortcuts.
enum DeadCellsCheats {
    private static func setting(
        _ id: String, _ icon: TrainerSemanticIcon, kind: TrainerCheatKind = .toggle,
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
        _ id: String, _ icon: TrainerSemanticIcon, _ command: DeadCellsCommand,
        help: Bool = false, shortcut: Bool = true
    ) -> TrainerCheatDefinition {
        TrainerCheatDefinition(
            id: id, kind: .oneShot, label: .key("deadcells.feature.\(id)"),
            help: help ? .key("deadcells.feature.\(id).help") : nil, icon: icon,
            action: .init(command: command.rawValue), shortcutID: shortcut ? id : nil
        )
    }

    static let invincibility = setting("invincibility", .shield)
    static let infiniteHealth = setting("infiniteHealth", .heart)
    static let noSkillCooldowns = setting("noSkillCooldowns", .timerOff, help: "deadcells.feature.noSkillCooldowns.help")
    static let infiniteAmmo = setting("infiniteAmmo", .charges, help: "deadcells.feature.infiniteAmmo.help")
    static let rapidFire = setting("rapidFire", .trails, help: "deadcells.feature.rapidFire.help")
    static let invisible = setting("invisible", .eyeOff, help: "deadcells.feature.invisible.help")
    static let infiniteGold = setting("infiniteGold", .coin, help: "deadcells.feature.infiniteGold.help")
    static let infiniteCells = setting("infiniteCells", .cell, help: "deadcells.feature.infiniteCells.help")
    static let noMalaise = setting("noMalaise", .medicalShield)
    static let freezeTimer = setting("freezeTimer", .pause)
    static let infiniteFlasks = setting("infiniteFlasks", .flask)
    static let unlimitedJumps = setting("unlimitedJumps", .jump)
    static let revealHidden = setting("revealHidden", .focus, help: "deadcells.feature.revealHidden.help")
    static let oneHitKills = setting("oneHitKills", .bolt, help: "deadcells.feature.oneHitKills.help")
    static let noKnockback = setting("noKnockback", .stand, help: "deadcells.feature.noKnockback.help")
    static let freeMovement = setting("freeMovement", .move)
    static let ignoreDoorConditions = setting("ignoreDoorConditions", .unlock)
    static let equipmentDropChance = setting("equipmentDropChance", .armor, kind: .value,
        label: "deadcells.field.equipmentDropChance", help: "deadcells.equipmentDropChance.help")
    static let extraFoodDropChance = setting("extraFoodDropChance", .fish, kind: .value,
        label: "deadcells.field.extraFoodDropChance", help: "deadcells.extraFoodDropChance.help")
    static let extraGemDropChance = setting("extraGemDropChance", .dropCrystal, kind: .value,
        label: "deadcells.field.extraGemDropChance", help: "deadcells.extraGemDropChance.help")
    static let blueprintDropChance = setting("blueprintDropChance", .documentDrop, kind: .value, label: "deadcells.field.blueprintDropChance", help: "deadcells.blueprintChance.help")
    static let damageMultiplier = setting("damageMultiplier", .hit, kind: .value, help: "deadcells.damageMultiplier.help")
    static let cellsMultiplier = setting("cellsMultiplier", .cells, kind: .value, label: "deadcells.field.cellsMultiplier", help: "deadcells.cellsMultiplier.help")
    static let movementSpeed = setting("movementSpeed", .shoe, kind: .value, help: "deadcells.movementSpeed.help")
    static let gameSpeed = setting("gameSpeed", .speedometer, kind: .value, help: "deadcells.feature.gameSpeed.help")
    static let refillFlasks = action("refillFlasks", .plus, .liveRefillFlasks)
    static let liftCurse = action("liftCurse", .brokenMask, .liveSet)
    static let clearMalaise = action("clearMalaise", .clean, .liveSet)
    static let addScroll = action("addScroll", .addScroll, .liveAddScroll, help: true)
    static let revealMap = action("revealMap", .map, .liveEncounter)
    static let activateTeleporters = action("activateTeleporters", .portal, .liveEncounter)
    static let refreshShop = action("refreshShop", .refresh, .liveRefreshShop, help: true)
    static let teleportToExit = action("teleportToExit", .skip, .liveEncounter)
    static let restockShop = action("restockShop", .box, .liveRestockShop, help: true)
    static let resetMutations = action("resetMutations", .undo, .liveResetMutations, help: true, shortcut: false)
    static let makeLegendary = action("makeLegendary", .crown, .liveMakeLegendary, help: true, shortcut: false)
    static let reforge = action("reforge", .hammer, .liveReforge, help: true, shortcut: false)
    static let collectorProgress = action("collectorProgress", .documentCheck, .liveCompleteCollector, help: true, shortcut: false)

    static let commonToggles = [
        invincibility, infiniteHealth, noSkillCooldowns, infiniteAmmo, rapidFire,
        invisible, infiniteGold, infiniteCells, noMalaise, freezeTimer,
    ]
    static let runToggles = [infiniteFlasks, unlimitedJumps, revealHidden, oneHitKills, noKnockback, freeMovement, ignoreDoorConditions]
    static let expandedSettings = [damageMultiplier, cellsMultiplier, movementSpeed]
    static let runSettings = [equipmentDropChance, extraFoodDropChance, extraGemDropChance, blueprintDropChance]
    static let runActions = [
        refillFlasks, liftCurse, clearMalaise, addScroll, revealMap, activateTeleporters, refreshShop, teleportToExit, restockShop,
    ]
    static let catalog = TrainerCheatCatalog(
        definitions: commonToggles + runToggles + runSettings + expandedSettings + [gameSpeed] + runActions
            + [resetMutations, makeLegendary, reforge, collectorProgress]
    )
}
