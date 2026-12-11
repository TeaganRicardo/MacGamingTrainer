import Foundation
import TrainerCore

/// Module-specific icons. Shared visual roles come from Core.
enum DeadCellsIcon {
    static let flask = "flask.fill"
    static let scroll = "scroll.fill"
    static let curse = "xmark.seal.fill"
    static let malaise = "allergens"
    static let ammo = "target"
    static let invisible = "eye.slash.fill"
    static let noKnockback = "figure.stand"
    static let jumps = "arrow.up.to.line"
    static let freeMovement = "move.3d"
    static let freezeTimer = "pause.circle.fill"
    static let map = "map.fill"
    static let shop = "cart.fill"
    static let teleportToExit = "forward.end.fill"
    static let mutation = "atom"
    static let removeMutation = "minus.circle.fill"
    static let reset = "arrow.triangle.2.circlepath"
    static let legendary = "crown.fill"
    static let reforge = "arrow.3.trianglepath"
    static let modifier = "wand.and.stars"
    static let outfit = "tshirt.fill"
    static let head = "person.crop.circle.fill"
    static let progression = "lock.open.fill"
    static let blueprint = "doc.text.fill"
    static let rune = "seal.fill"
    static let forge = "hammer.fill"
    static let collector = "hourglass"
}

/// One value or function of the module's design. Only Infinite Health and
/// Game Speed exist today, as desired settings in the backend. Everything here
/// is laid out on the page and in search so the whole design is visible, and
/// each entry is disabled with one reason. An entry leaves this table when its
/// backend command exists.
struct DeadCellsPlannedFunction: Identifiable {
    enum Blocker {
        /// A value read from the game: the module cannot reach the game yet.
        case connection
        /// Nothing implements it yet.
        case notImplemented
    }

    let id: String
    let titleKey: String
    let icon: String
    let section: DeadCellsWorkbenchSection
    let blocker: Blocker
    /// Search shows this instead of the section title, for Save Editor fields.
    var detailKey: String?

    var reason: TrainerTextToken {
        switch blocker {
        case .connection: TrainerTextToken(key: "deadcells.status.connectionUnavailable")
        case .notImplemented: TrainerTextToken(key: "deadcells.status.notImplemented")
        }
    }
}

enum DeadCellsPlannedFunctions {
    typealias Function = DeadCellsPlannedFunction

    private static func value(_ id: String, _ key: String, _ icon: String) -> Function {
        Function(id: id, titleKey: key, icon: icon, section: .values, blocker: .connection)
    }

    private static func planned(_ id: String, _ section: DeadCellsWorkbenchSection, _ icon: String) -> Function {
        Function(id: id, titleKey: "deadcells.feature.\(id)", icon: icon, section: section, blocker: .notImplemented)
    }

    private static func saveField(_ id: String, _ key: String, _ icon: String) -> Function {
        Function(id: "saveEditor.\(id)", titleKey: key, icon: icon, section: .management,
                 blocker: .notImplemented, detailKey: "deadcells.saveEditor.title")
    }

    // MARK: Values. The first four are always visible; the rest sit under Expand.

    static let health = value("health", "deadcells.vital.health", TrainerSemanticIcon.Concept.vitality)
    static let cells = value("cells", "deadcells.metric.cells", TrainerSemanticIcon.Concept.item)
    static let gold = value("gold", "deadcells.metric.gold", TrainerSemanticIcon.Concept.currency)
    static let flasks = value("flasks", "deadcells.metric.flasks", DeadCellsIcon.flask)
    static let brutality = value("brutality", "deadcells.stat.brutality", TrainerSemanticIcon.Concept.impact)
    static let tactics = value("tactics", "deadcells.stat.tactics", TrainerSemanticIcon.Concept.precision)
    static let survival = value("survival", "deadcells.stat.survival", TrainerSemanticIcon.Concept.defense)
    static let curse = value("curse", "deadcells.metric.curse", DeadCellsIcon.curse)
    static let malaise = value("malaise", "deadcells.metric.malaise", DeadCellsIcon.malaise)
    static let ammo = value("ammo", "deadcells.metric.ammo", DeadCellsIcon.ammo)
    static let scrollFragments = value("scrollFragments", "deadcells.field.scrollFragments", DeadCellsIcon.scroll)
    static let levelTime = value("levelTime", "deadcells.metric.levelTime", TrainerSemanticIcon.Concept.timer)
    static let blueprintDropChance = value("blueprintDropChance", "deadcells.field.blueprintDropChance", DeadCellsIcon.blueprint)
    static let areaKills = value("areaKills", "deadcells.field.areaKills", TrainerSemanticIcon.Concept.impact)
    /// Read-only: difficulty is chosen before a run.
    static let activeBossCells = value("activeBossCells", "deadcells.field.activeBossCells",
                                       TrainerSemanticIcon.Concept.level)
    static let damageMultiplier = Function(
        id: "damageMultiplier", titleKey: "deadcells.feature.damageMultiplier", icon: TrainerSemanticIcon.Concept.impact,
        section: .values, blocker: .connection, detailKey: "deadcells.damageMultiplier.help"
    )
    static let cellsMultiplier = Function(
        id: "cellsMultiplier", titleKey: "deadcells.field.cellsMultiplier", icon: TrainerSemanticIcon.Concept.item,
        section: .values, blocker: .connection, detailKey: "deadcells.cellsMultiplier.help"
    )
    static let goldMultiplier = planned("goldMultiplier", .values, TrainerSemanticIcon.Concept.currency)
    static let movementSpeed = Function(
        id: "movementSpeed", titleKey: "deadcells.feature.movementSpeed", icon: TrainerSemanticIcon.Concept.movement,
        section: .values, blocker: .connection, detailKey: "deadcells.movementSpeed.help"
    )

    // MARK: Common Controls, after Infinite Health.

    static let invincibility = planned("invincibility", .common, TrainerSemanticIcon.Concept.protection)
    static let oneHitKills = planned("oneHitKills", .runActions, TrainerSemanticIcon.Concept.impact)
    static let infiniteFlasks = planned("infiniteFlasks", .runActions, DeadCellsIcon.flask)
    static let infiniteAmmo = planned("infiniteAmmo", .common, DeadCellsIcon.ammo)
    static let rapidFire = planned("rapidFire", .common, TrainerSemanticIcon.Concept.actionSpeed)
    static let noSkillCooldowns = planned("noSkillCooldowns", .common, TrainerSemanticIcon.Concept.timer)
    static let noMalaise = planned("noMalaise", .common, DeadCellsIcon.malaise)
    static let invisible = planned("invisible", .common, DeadCellsIcon.invisible)
    static let noKnockback = planned("noKnockback", .runActions, DeadCellsIcon.noKnockback)
    static let infiniteGold = planned("infiniteGold", .common, TrainerSemanticIcon.Concept.currency)
    static let infiniteCells = planned("infiniteCells", .common, TrainerSemanticIcon.Concept.item)
    static let unlimitedJumps = planned("unlimitedJumps", .runActions, DeadCellsIcon.jumps)
    static let freeMovement = planned("freeMovement", .runActions, DeadCellsIcon.freeMovement)
    static let freezeTimer = planned("freezeTimer", .common, DeadCellsIcon.freezeTimer)

    // MARK: Run Actions.

    static let refillFlasks = planned("refillFlasks", .runActions, DeadCellsIcon.flask)
    static let liftCurse = planned("liftCurse", .runActions, DeadCellsIcon.curse)
    static let clearMalaise = planned("clearMalaise", .runActions, DeadCellsIcon.malaise)
    static let addScroll = planned("addScroll", .runActions, DeadCellsIcon.scroll)
    static let revealMap = planned("revealMap", .runActions, DeadCellsIcon.map)
    static let refreshShop = planned("refreshShop", .runActions, DeadCellsIcon.shop)
    static let restockShop = planned("restockShop", .runActions, DeadCellsIcon.shop)
    static let teleportToExit = planned("teleportToExit", .runActions, DeadCellsIcon.teleportToExit)

    // MARK: Mutations.

    static let acquireMutation = planned("acquireMutation", .mutations, DeadCellsIcon.mutation)
    static let removeMutation = planned("removeMutation", .mutations, DeadCellsIcon.removeMutation)
    static let resetMutations = planned("resetMutations", .mutations, DeadCellsIcon.reset)

    // MARK: Equipment: tune what is equipped, generate new gear, wear cosmetics.

    static let gearLevel = planned("gearLevel", .equipment, TrainerSemanticIcon.Concept.level)
    static let quality = planned("quality", .equipment, TrainerSemanticIcon.Concept.quality)
    static let makeLegendary = planned("makeLegendary", .equipment, DeadCellsIcon.legendary)
    static let reforge = planned("reforge", .equipment, DeadCellsIcon.reforge)
    static let setModifier = planned("setModifier", .equipment, DeadCellsIcon.modifier)
    static let acquireEquipment = planned("acquireEquipment", .equipment, TrainerSemanticIcon.Action.acquire)
    static let wearOutfit = planned("wearOutfit", .equipment, DeadCellsIcon.outfit)
    static let wearHead = planned("wearHead", .equipment, DeadCellsIcon.head)

    // MARK: Progression, live. The Save Editor plans the same data below.

    static let bossStemCells = Function(id: "bossStemCells", titleKey: "deadcells.metric.bossStemCells",
                                        icon: TrainerSemanticIcon.Concept.level, section: .progression,
                                        blocker: .connection)
    static let forgeLevel = Function(id: "forgeLevel", titleKey: "deadcells.metric.forgeLevel",
                                     icon: DeadCellsIcon.forge, section: .progression, blocker: .connection)
    static let recyclingLevel = Function(id: "recyclingLevel", titleKey: "deadcells.metric.recyclingLevel",
                                         icon: DeadCellsIcon.reset, section: .progression, blocker: .connection)
    static let goldReservesLevel = Function(id: "goldReservesLevel", titleKey: "deadcells.metric.goldReservesLevel",
                                            icon: TrainerSemanticIcon.Concept.currency, section: .progression,
                                            blocker: .connection)
    static let unlockBlueprint = planned("unlockBlueprint", .progression, DeadCellsIcon.blueprint)
    static let unlockRune = planned("unlockRune", .progression, DeadCellsIcon.rune)
    static let unlockOutfit = planned("unlockOutfit", .progression, DeadCellsIcon.outfit)
    static let collectorProgress = planned("collectorProgress", .progression, DeadCellsIcon.collector)

    // MARK: Game Management.

    static let saveEditor = Function(id: "saveEditor", titleKey: "deadcells.saveEditor.title",
                                     icon: TrainerSemanticIcon.Tool.saveEditor, section: .management,
                                     blocker: .notImplemented)
    /// Planned Save Editor fields. They are in search; the window is not built.
    static let saveEditorFields = [
        saveField("blueprints", "deadcells.saveEditor.blueprints", DeadCellsIcon.blueprint),
        saveField("runes", "deadcells.saveEditor.runes", DeadCellsIcon.rune),
        saveField("outfits", "deadcells.saveEditor.outfits", DeadCellsIcon.outfit),
        saveField("bossStemCells", "deadcells.metric.bossStemCells", TrainerSemanticIcon.Concept.level),
        saveField("forgeLevel", "deadcells.metric.forgeLevel", DeadCellsIcon.forge),
        saveField("recyclingLevel", "deadcells.metric.recyclingLevel", DeadCellsIcon.reset),
        saveField("goldReservesLevel", "deadcells.metric.goldReservesLevel", TrainerSemanticIcon.Concept.currency),
    ]

    // MARK: Groups, in page order.

    static let primaryValues = [health, cells, gold, flasks]
    static let expandedValues = [
        brutality, tactics, survival, curse, malaise, ammo, scrollFragments, levelTime, areaKills, activeBossCells, blueprintDropChance,
        damageMultiplier, cellsMultiplier, goldMultiplier, movementSpeed,
    ]
    enum CommonToggle: Identifiable {
        case infiniteHealth
        case planned(Function)

        var id: String {
            switch self {
            case .infiniteHealth: DeadCellsShortcutAction.infiniteHealth.rawValue
            case .planned(let function): function.id
            }
        }

        var plannedFunction: Function? {
            if case .planned(let function) = self { return function }
            return nil
        }
    }

    static let commonToggles: [CommonToggle] = [
        .planned(invincibility), .infiniteHealth, .planned(noSkillCooldowns),
        .planned(infiniteAmmo), .planned(rapidFire), .planned(invisible),
        .planned(infiniteGold), .planned(infiniteCells), .planned(noMalaise), .planned(freezeTimer),
    ]
    static let runToggles = [infiniteFlasks, unlimitedJumps, oneHitKills, noKnockback, freeMovement]
    static let runActions = [refillFlasks, liftCurse, clearMalaise, addScroll, revealMap, refreshShop, teleportToExit, restockShop]
    static let mutations = [removeMutation, resetMutations, acquireMutation]
    static let equipment = [
        gearLevel, quality, makeLegendary, reforge, setModifier, acquireEquipment, wearOutfit, wearHead,
    ]
    static let progressionValues = [bossStemCells, forgeLevel, recyclingLevel, goldReservesLevel]
    static let progressionActions = [unlockBlueprint, unlockRune, unlockOutfit, collectorProgress]
    static let all = primaryValues + expandedValues + commonToggles.compactMap(\.plannedFunction)
        + runToggles + runActions + mutations + equipment + progressionValues + progressionActions


    // MARK: Picker choices known without the game. Anything read from the
    // game's data (mutations, gear, modifiers, outfits, runes) stays empty.

    /// The Scroll of Power stat choices.
    static let scrollStats = [brutality, tactics, survival].map(\.titleKey)
    /// The mutation groups.
    static let mutationGroups = scrollStats + ["deadcells.feature.mutationGroup.general"]
    /// The equipment slots.
    static let slots = DeadCellsEquipmentSlot.allCases.map(\.titleKey)
}
