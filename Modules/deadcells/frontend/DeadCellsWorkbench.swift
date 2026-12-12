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

/// Search destinations for game-specific editors, observations and catalog controls.
struct DeadCellsDestination: Identifiable {
    let id: String
    let titleKey: String
    let icon: String
    let section: DeadCellsWorkbenchSection
    var detailKey: String?
}

enum DeadCellsWorkbench {
    typealias Function = DeadCellsDestination

    private static func value(_ id: String, _ key: String, _ icon: String) -> Function {
        Function(id: id, titleKey: key, icon: icon, section: .values)
    }

    private static func editor(_ id: String, _ section: DeadCellsWorkbenchSection, _ icon: String) -> Function {
        Function(id: id, titleKey: "deadcells.feature.\(id)", icon: icon, section: section)
    }

    private static func destination(_ cheat: TrainerCheatDefinition, _ section: DeadCellsWorkbenchSection) -> Function {
        Function(id: cheat.id, titleKey: cheat.label.rawKey, icon: cheat.icon,
                 section: section, detailKey: section == .values ? cheat.help?.rawKey : nil)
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
    static let areaKills = value("areaKills", "deadcells.field.areaKills", TrainerSemanticIcon.Concept.impact)
    /// Read-only: difficulty is chosen before a run.
    static let activeBossCells = value("activeBossCells", "deadcells.field.activeBossCells",
                                       TrainerSemanticIcon.Concept.level)
    // MARK: Mutations.

    static let acquireMutation = editor("acquireMutation", .mutations, DeadCellsIcon.mutation)
    static let removeMutation = editor("removeMutation", .mutations, DeadCellsIcon.removeMutation)
    static let resetMutations = destination(DeadCellsCheats.resetMutations, .mutations)

    // MARK: Equipment: tune what is equipped, generate new gear, wear cosmetics.

    static let gearLevel = editor("gearLevel", .equipment, TrainerSemanticIcon.Concept.level)
    static let quality = editor("quality", .equipment, TrainerSemanticIcon.Concept.quality)
    static let makeLegendary = destination(DeadCellsCheats.makeLegendary, .equipment)
    static let reforge = destination(DeadCellsCheats.reforge, .equipment)
    static let setModifier = editor("setModifier", .equipment, DeadCellsIcon.modifier)
    static let acquireEquipment = editor("acquireEquipment", .equipment, TrainerSemanticIcon.Action.acquire)
    static let wearOutfit = editor("wearOutfit", .equipment, DeadCellsIcon.outfit)
    static let wearHead = editor("wearHead", .equipment, DeadCellsIcon.head)

    // MARK: Permanent progress

    static let bossStemCells = Function(id: "bossStemCells", titleKey: "deadcells.metric.bossStemCells",
                                        icon: TrainerSemanticIcon.Concept.level, section: .progression)
    static let forgeLevel = Function(id: "forgeLevel", titleKey: "deadcells.metric.forgeLevel",
                                     icon: DeadCellsIcon.forge, section: .progression)
    static let recyclingLevel = Function(id: "recyclingLevel", titleKey: "deadcells.metric.recyclingLevel",
                                         icon: DeadCellsIcon.reset, section: .progression)
    static let goldReservesLevel = Function(id: "goldReservesLevel", titleKey: "deadcells.metric.goldReservesLevel",
                                            icon: TrainerSemanticIcon.Concept.currency, section: .progression)
    static let unlockBlueprint = editor("unlockBlueprint", .progression, DeadCellsIcon.blueprint)
    static let unlockRune = editor("unlockRune", .progression, DeadCellsIcon.rune)
    static let unlockOutfit = editor("unlockOutfit", .progression, DeadCellsIcon.outfit)
    static let collectorProgress = destination(DeadCellsCheats.collectorProgress, .progression)

    // MARK: Groups, in page order.

    static let primaryValues = [health, cells, gold, flasks]
    static let expandedValues = [
        brutality, tactics, survival, curse, malaise, ammo, scrollFragments, levelTime, areaKills, activeBossCells,
    ] + DeadCellsCheats.expandedSettings.map { destination($0, .values) }
    static let common = (DeadCellsCheats.commonToggles + [DeadCellsCheats.gameSpeed]).map { destination($0, .common) }
    static let run = (DeadCellsCheats.runToggles + DeadCellsCheats.runActions).map { destination($0, .runActions) }
    static let mutations = [removeMutation, resetMutations, acquireMutation]
    static let equipment = [
        gearLevel, quality, makeLegendary, reforge, setModifier, acquireEquipment, wearOutfit, wearHead,
    ]
    static let progressionValues = [bossStemCells, forgeLevel, recyclingLevel, goldReservesLevel]
    static let progressionActions = [unlockBlueprint, unlockRune, unlockOutfit, collectorProgress]
    static let all = primaryValues + expandedValues + common + run
        + mutations + equipment + progressionValues + progressionActions
}
