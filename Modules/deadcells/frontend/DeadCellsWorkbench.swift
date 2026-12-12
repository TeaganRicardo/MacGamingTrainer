import Foundation
import TrainerCore

/// Search destinations for game-specific editors, observations and catalog controls.
struct DeadCellsDestination: Identifiable {
    let id: String
    let titleKey: String
    let icon: TrainerSemanticIcon
    let section: DeadCellsWorkbenchSection
    var detailKey: String?
}

enum DeadCellsWorkbench {
    typealias Function = DeadCellsDestination

    private static func value(_ id: String, _ key: String, _ icon: TrainerSemanticIcon) -> Function {
        Function(id: id, titleKey: key, icon: icon, section: .values)
    }

    private static func editor(_ id: String, _ section: DeadCellsWorkbenchSection, _ icon: TrainerSemanticIcon) -> Function {
        Function(id: id, titleKey: "deadcells.feature.\(id)", icon: icon, section: section)
    }

    private static func destination(_ cheat: TrainerCheatDefinition, _ section: DeadCellsWorkbenchSection) -> Function {
        Function(id: cheat.id, titleKey: cheat.label.rawKey, icon: cheat.icon,
                 section: section, detailKey: section == .values ? cheat.help?.rawKey : nil)
    }

    // MARK: Values. The first four are always visible; the rest sit under Expand.

    static let health = value("health", "deadcells.vital.health", .heart)
    static let cells = value("cells", "deadcells.metric.cells", .cell)
    static let gold = value("gold", "deadcells.metric.gold", .coin)
    static let flasks = value("flasks", "deadcells.metric.flasks", .flask)
    static let brutality = value("brutality", "deadcells.stat.brutality", .claws)
    static let tactics = value("tactics", "deadcells.stat.tactics", .fork)
    static let survival = value("survival", "deadcells.stat.survival", .leafShield)
    static let curse = value("curse", "deadcells.metric.curse", .mask)
    static let malaise = value("malaise", "deadcells.metric.malaise", .microbe)
    static let ammo = value("ammo", "deadcells.metric.ammo", .charges)
    static let scrollFragments = value("scrollFragments", "deadcells.field.scrollFragments", .scroll)
    static let levelTime = value("levelTime", "deadcells.metric.levelTime", .timer)
    static let areaKills = value("areaKills", "deadcells.field.areaKills", .skull)
    static let extraJumps = value("extraJumps", "deadcells.field.extraJumps", .jump)
    /// Read-only: difficulty is chosen before a run.
    static let activeBossCells = value("activeBossCells", "deadcells.field.activeBossCells",
                                       .activeCell)
    // MARK: Mutations.

    static let acquireMutation = editor("acquireMutation", .mutations, .branches)
    static let removeMutation = editor("removeMutation", .mutations, .prune)
    static let resetMutations = destination(DeadCellsCheats.resetMutations, .mutations)

    // MARK: Equipment: tune what is equipped, generate new gear, wear cosmetics.

    static let gearLevel = editor("gearLevel", .equipment, .level)
    static let quality = editor("quality", .equipment, .gem)
    static let makeLegendary = destination(DeadCellsCheats.makeLegendary, .equipment)
    static let reforge = destination(DeadCellsCheats.reforge, .equipment)
    static let setModifier = editor("setModifier", .equipment, .hexStar)
    static let acquireEquipment = editor("acquireEquipment", .equipment, .exchange)
    static let wearOutfit = editor("wearOutfit", .equipment, .outfit)
    static let wearHead = editor("wearHead", .equipment, .head)

    // MARK: Permanent progress

    static let bossStemCells = Function(id: "bossStemCells", titleKey: "deadcells.metric.bossStemCells",
                                        icon: .diamondCell, section: .progression)
    static let forgeLevel = Function(id: "forgeLevel", titleKey: "deadcells.metric.forgeLevel",
                                     icon: .anvil, section: .progression)
    static let recyclingLevel = Function(id: "recyclingLevel", titleKey: "deadcells.metric.recyclingLevel",
                                         icon: .recycle, section: .progression)
    static let goldReservesLevel = Function(id: "goldReservesLevel", titleKey: "deadcells.metric.goldReservesLevel",
                                            icon: .chest, section: .progression)
    static let unlockBlueprint = editor("unlockBlueprint", .progression, .documentStar)
    static let unlockRune = editor("unlockRune", .progression, .tablet)
    static let unlockOutfit = editor("unlockOutfit", .progression, .pattern)
    static let collectorProgress = destination(DeadCellsCheats.collectorProgress, .progression)

    // MARK: Groups, in page order.

    static let primaryValues = [health, cells, gold, flasks]
    static let expandedValues = [
        brutality, tactics, survival, curse, malaise, ammo, scrollFragments, levelTime, areaKills, activeBossCells, extraJumps,
    ] + DeadCellsCheats.expandedSettings.map { destination($0, .values) }
    static let common = (DeadCellsCheats.commonToggles + [DeadCellsCheats.gameSpeed]).map { destination($0, .common) }
    static let run = (DeadCellsCheats.runToggles + DeadCellsCheats.runActions + DeadCellsCheats.runSettings)
        .map { destination($0, .runActions) }
    static let mutations = [removeMutation, resetMutations, acquireMutation]
    static let equipment = [
        gearLevel, quality, makeLegendary, reforge, setModifier, acquireEquipment, wearOutfit, wearHead,
    ]
    static let progressionValues = [bossStemCells, forgeLevel, recyclingLevel, goldReservesLevel]
    static let progressionActions = [unlockBlueprint, unlockRune, unlockOutfit, collectorProgress]
    static let all = primaryValues + expandedValues + common + run
        + mutations + equipment + progressionValues + progressionActions
}
